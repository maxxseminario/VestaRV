-- VestaRV: I2C master clock-stretch testbench
-- Checks the I2C master against a slave model that can hold SCL low at any clock of any byte
-- Also covers the order of flags and bus events, a NACK, and a second master that wins the bus

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity I2C_stretch_tb is
end entity I2C_stretch_tb;

architecture sim of I2C_stretch_tb is

    -- === Constants and types ===
    -- Bus clock period and slave address
    constant PERIOD : time                         := 100 ns;
    constant ADDR   : std_logic_vector(6 downto 0) := "1000010";

    -- Bytes that the slave sends, and bytes that the master writes
    type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);
    constant RD_DATA : byte_arr(1 to 4) := (x"A5", x"3C", x"81", x"7E");
    constant WR_DATA : byte_arr(1 to 4) := (x"C3", x"5A", x"18", x"E7");

    -- Values of hold_byte that select every byte or none
    constant EVERY : integer := -1;
    constant NEVER : integer := -2;

    -- Steps of the master clock from the release of SCL to a START or STOP, for each divider
    type steps_arr is array (natural range <>) of positive;
    constant SETUP_STEPS : steps_arr(0 to 3) := (3, 1, 1, 1);

    -- Fine step for the release of SCL around a clock edge
    constant EDGE_STEP : time := 100 ps;

    -- What the master sends after the last byte of a read
    type ending_t is (END_STOP, END_RESTART);

    -- === Signal declarations ===
    -- Clock, reset and register bus
    signal smclk     : std_logic    := '0';
    signal resetn    : std_logic    := '0';
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Open-drain pins
    signal SDA_IN        : std_logic;
    signal SDA_DIR       : std_logic;
    signal SCL_IN        : std_logic;
    signal SCL_DIR       : std_logic;
    signal slv_sda_low   : std_logic := '0';
    signal slv_scl_low   : std_logic := '0';
    signal rival_sda_low : std_logic := '0';
    signal rival_scl_low : std_logic := '0';

    -- Flags of the START and STOP, counted against the bus
    signal irq_msts : std_logic;
    signal irq_msps : std_logic;
    signal n_msts   : natural := 0;
    signal n_msps   : natural := 0;
    signal n_early  : natural := 0;

    -- Second master: a request to win the next transfer, and its clock phase
    signal rival_go    : boolean := false;
    signal rival_done  : boolean := false;
    signal rival_phase : time    := 0 ns;
    signal rival_addr  : std_logic_vector(7 downto 0) := x"00";

    -- Where the slave holds SCL, and for how long after the master lets go
    signal hold_byte : integer := NEVER;
    signal hold_bit  : natural := 8;
    signal hold_time : time    := 0 ns;
    signal hold_req  : boolean := false;

    -- Byte that the slave does not acknowledge
    signal nack_byte : integer := NEVER;

    -- What the slave model saw since reset
    signal n_start   : natural                   := 0;
    signal n_stop    : natural                   := 0;
    signal n_clk     : natural                   := 0;
    signal n_byte    : natural                   := 0;
    signal n_hold    : natural                   := 0;
    signal slv_rx    : byte_arr(0 to 15)         := (others => x"00");
    signal slv_ack   : std_logic_vector(0 to 15) := (others => 'U');
    signal min_high  : time                      := time'high;
    signal min_setup : time                      := time'high;
    signal min_hold  : time                      := time'high;

    -- Check counter
    shared variable sb : scoreboard;

begin

    -- === Clock, time limit, bus and device under test ===
    clock_gen(smclk, PERIOD);
    time_limit("I2C_STRETCH_TB", 100 ms);

    -- Open-drain bus
    SDA_IN <= '0' when SDA_DIR = '1' or slv_sda_low = '1' or rival_sda_low = '1' else '1';
    SCL_IN <= '0' when SCL_DIR = '1' or slv_scl_low = '1' or rival_scl_low = '1' else '1';

    -- I2C peripheral
    dut : entity work.I2C
        port map (
            smclk       => smclk,
            resetn      => resetn,
            irq_str     => open,
            irq_spr     => open,
            irq_msts    => irq_msts,
            irq_msps    => irq_msps,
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
        variable active  : boolean := false;
        variable first   : boolean := false;
        variable reading : boolean := false;
        variable bits    : natural := 0;
        variable bytes   : natural := 0;
        variable shift   : std_logic_vector(7 downto 0);
        variable ack     : std_logic;
        variable t_rise  : time := 0 ns;
        variable t_start : time := 0 ns;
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
            min_setup   <= time'high;
            min_hold    <= time'high;

        -- START or repeated START
        elsif falling_edge(SDA_IN) and SCL_IN = '1' and not SCL_IN'event then
            n_start <= n_start + 1;
            t_start := now;
            if now - t_rise < min_setup then
                min_setup <= now - t_rise;
            end if;
            active  := true;
            first   := true;
            reading := false;
            bits    := 0;

        -- STOP
        elsif rising_edge(SDA_IN) and SCL_IN = '1' and not SCL_IN'event then
            n_stop      <= n_stop + 1;
            if now - t_rise < min_setup then
                min_setup <= now - t_rise;
            end if;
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
                if now - t_start < min_hold then
                    min_hold <= now - t_start;
                end if;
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

    -- === Second master ===
    -- Joins the START of the DUT, sends an address and two bytes, then a STOP
    rival_proc : process
        constant DATA : byte_arr(0 to 1) := (x"FF", x"A5");

        -- Sends one bit, with the clock shared between both masters
        procedure put_bit(b : in std_logic) is
        begin
            rival_sda_low <= not b;
            wait for rival_phase;
            rival_scl_low <= '0';
            if SCL_IN = '0' then
                wait until SCL_IN = '1';
            end if;
            wait until SCL_IN = '0' for rival_phase;
            rival_scl_low <= '1';
            wait for PERIOD / 10;
        end procedure;
    begin
        wait until rival_go;
        rival_done <= false;
        wait until SDA_IN = '0';
        rival_sda_low <= '1';
        wait until SCL_IN = '0' for rival_phase;
        rival_scl_low <= '1';
        wait for PERIOD / 10;
        for i in 7 downto 0 loop
            put_bit(rival_addr(i));
        end loop;
        put_bit('1');
        for k in DATA'range loop
            for i in 7 downto 0 loop
                put_bit(DATA(k)(i));
            end loop;
            put_bit('1');
        end loop;
        rival_sda_low <= '1';
        wait for rival_phase;
        rival_scl_low <= '0';
        wait for rival_phase;
        rival_sda_low <= '0';
        rival_done    <= true;
    end process;

    -- Counts the START and STOP flags, and those that come before their condition
    flag_proc : process(resetn, irq_msts, irq_msps)
    begin
        if resetn = '0' then
            n_msts  <= 0;
            n_msps  <= 0;
            n_early <= 0;
        else
            if rising_edge(irq_msts) then
                n_msts <= n_msts + 1;
                if n_start <= n_msts then
                    n_early <= n_early + 1;
                end if;
            end if;
            if rising_edge(irq_msps) then
                n_msps <= n_msps + 1;
                if n_stop <= n_msps then
                    n_early <= n_early + 1;
                end if;
            end if;
        end if;
    end process;

    -- === Tests ===
    -- Runs every test case
    stim_proc : process
        variable rdw  : std_logic_vector(31 downto 0);
        variable held : natural;

        -- Clock divider, and the length of one master clock period
        variable div  : natural;
        variable tick : time;

        -- Holds in tenths of a master clock period
        type int_arr is array (natural range <>) of positive;
        constant HOLDS : int_arr(0 to 5) := (5, 12, 19, 27, 100, 613);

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
            sb.check(r(flag) = '1', tag & ": I2CxSR bit " & integer'image(flag) & " is set in time");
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
            w(I2CMSTSIE_LSB)                  := '1';
            w(I2CMSPSIE_LSB)                  := '1';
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
            sb.check_true(tag & ": shortest SCL high " & time'image(min_high), min_high >= tick);
            sb.check_true(tag & ": shortest START hold " & time'image(min_hold), min_hold >= tick);
            sb.check_true(tag & ": START flags " & integer'image(n_msts), n_msts = starts);
            sb.check_true(tag & ": STOP flags " & integer'image(n_msps), n_msps = 1);
            sb.check_true(tag & ": early flags " & integer'image(n_early), n_early = 0);
            if hold_byte = NEVER then
                sb.check_true(tag & ": START and STOP setup " & time'image(min_setup),
                              min_setup = SETUP_STEPS(div) * tick);
            elsif hold_time > tick then
                sb.check_true(tag & ": START and STOP setup " & time'image(min_setup), min_setup >= tick);
            end if;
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
                sb.check_bit(TAG & ": acknowledge " & integer'image(i), slv_ack(i), to_sl(i = n));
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

        -- Writes n bytes, then reads one after a repeated START
        procedure write_read_case(
            n     : in positive;
            hbyte : in integer;
            htime : in time) is
            constant TAG : string := "write read " & integer'image(n) & " div " & integer'image(div)
                                     & " hold byte " & integer'image(hbyte) & " " & time'image(htime);
        begin
            open_bus(TAG, hbyte, 0, htime);
            send(TAG, ADDR & '0');
            for i in 1 to n loop
                send(TAG, WR_DATA(i));
            end loop;
            command(I2CMST_LSB);
            wait_flag(TAG, I2CMSTS_LSB);
            send(TAG, ADDR & '1');
            command(I2CMRB_LSB);
            wait_flag(TAG, I2CMXC_LSB);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxMRX, rdw);
            sb.check_slv(TAG & ": byte read", rdw(7 downto 0), RD_DATA(n + 2));
            close_bus(TAG, 2, n + 3);
        end procedure;

        -- Loses the bus to the second master, then waits for its STOP and writes one byte
        procedure rival_case(
            mine   : in std_logic_vector(7 downto 0);
            theirs : in std_logic_vector(7 downto 0);
            phase  : in time) is
            constant TAG : string := "rival " & hex(theirs) & " against " & hex(mine) & " div " & integer'image(div)
                                     & " phase " & time'image(phase);
        begin
            rival_addr  <= theirs;
            rival_phase <= phase;
            rival_go    <= true, false after 1 ns;
            open_bus(TAG, NEVER, 8, 0 ns);
            bus_write(smclk, pbus, RegSlotI2CxMTX, x"000000" & mine);
            wait_flag(TAG, I2CMARB_LSB);
            wait_flag(TAG, I2CMSPS_LSB);
            command(I2CMST_LSB);
            if not rival_done then
                wait until rival_done for 1 ms;
            end if;
            sb.check_true(TAG & ": the second master ends its transfer", rival_done);
            sb.check_true(TAG & ": only its START is on the bus", n_start = 1);
            sb.check_slv(TAG & ": its address", slv_rx(0), theirs);
            sb.check_slv(TAG & ": its first byte", slv_rx(1), x"FF");
            sb.check_slv(TAG & ": its second byte", slv_rx(2), x"A5");
            wait_flag(TAG, I2CMSTS_LSB);
            sb.check_true(TAG & ": one STOP before the next START", n_stop = 1 and n_start = 2);
            send(TAG, ADDR & '0');
            send(TAG, WR_DATA(1));
            command(I2CMSP_LSB);
            wait_flag(TAG, I2CMSPS_LSB);
            wait for 40 * PERIOD;
            sb.check_slv(TAG & ": own byte", slv_rx(4), WR_DATA(1));
            sb.check_true(TAG & ": own STOP", n_stop = 2 and SDA_IN = '1' and SCL_IN = '1');
        end procedure;

        -- The slave answers byte n of a write with a NACK, and can hold SCL before it
        procedure nack_case(
            n     : in natural;
            hbyte : in integer;
            htime : in time) is
            constant TAG : string := "slave NACK of byte " & integer'image(n) & " div " & integer'image(div)
                                     & " hold byte " & integer'image(hbyte) & " " & time'image(htime);
        begin
            nack_byte <= n;
            open_bus(TAG, hbyte, 8, htime);
            send(TAG, ADDR & '0');
            check_nack(TAG, to_sl(n = 0));
            for i in 1 to n loop
                send(TAG, WR_DATA(i));
                check_nack(TAG, to_sl(i = n));
            end loop;
            close_bus(TAG, 1, n + 1);
            check_nack(TAG, '0');
            nack_byte <= NEVER;
        end procedure;

        -- No hold
        procedure test_no_hold is
        begin
            held := n_hold;
            read_case(1, END_STOP, NEVER, 8, 0 ns);
            read_case(4, END_STOP, NEVER, 8, 0 ns);
            read_case(2, END_RESTART, NEVER, 8, 0 ns);
            write_case(3, NEVER, 8, 0 ns);
            sb.check_true("no hold was made", n_hold = held);
        end procedure;

        -- A NACK from the slave
        procedure test_slave_nack is
        begin
            nack_case(0, NEVER, 0 ns);
            nack_case(2, NEVER, 0 ns);
        end procedure;

        -- Hold in the address acknowledge, in the data bits and in the write acknowledge
        procedure test_hold_in_byte is
        begin
            read_case(2, END_STOP, 0, 8, 7130 ns);
            for b in 0 to 7 loop
                read_case(2, END_STOP, 1, b, 7130 ns);
            end loop;
            write_case(2, EVERY, 3, 7130 ns);
            write_case(2, EVERY, 8, 7130 ns);
        end procedure;

        -- Hold in the acknowledge that the master sends
        procedure test_hold_in_master_ack is
        begin
            for i in 1 to 4 loop
                read_case(1, END_STOP, 1, 8, i * 1730 ns);
                read_case(1, END_RESTART, 1, 8, i * 1730 ns);
                read_case(4, END_STOP, i, 8, 7130 ns);
                read_case(4, END_STOP, EVERY, 8, i * 1730 ns);
                read_case(3, END_RESTART, EVERY, 8, i * 1730 ns);
            end loop;
        end procedure;

        -- Hold after an acknowledge, before a STOP or repeated START
        procedure test_hold_after_ack is
            variable hold : time;
        begin
            write_read_case(1, NEVER, 0 ns);
            for i in HOLDS'range loop
                hold := tick * HOLDS(i) / 10;
                write_case(1, 2, 0, hold);
                write_case(3, 4, 0, hold);
                write_read_case(1, 2, hold);
                write_read_case(2, 3, hold);
                read_case(1, END_STOP, 2, 0, hold);
                read_case(3, END_STOP, 4, 0, hold);
                read_case(1, END_RESTART, 2, 0, hold);
                read_case(3, END_RESTART, 4, 0, hold);
            end loop;
            sb.check_true("holds were made", n_hold > held);
        end procedure;

        -- SCL released in fine steps around each clock edge of a master step
        procedure test_release_near_edge is
            variable hold : time;
        begin
            for i in 0 to 2 ** div - 1 loop
                for k in -12 to 8 loop
                    hold := tick + i * PERIOD + k * EDGE_STEP;
                    read_case(1, END_STOP, 1, 3, hold);
                    nack_case(1, 1, hold);
                end loop;
            end loop;
        end procedure;

        -- A second master wins the first, a middle or the last bit
        procedure test_arbitration is
            variable phase : time;
        begin
            for i in 1 to 4 loop
                phase := tick * i * 7 / 10 + 250 ns;
                rival_case(x"FE", x"7E", phase);
                rival_case(x"FE", x"EE", phase);
                rival_case(x"85", x"84", phase);
            end loop;
        end procedure;

    begin
        -- All cases at each clock divider
        for d in SETUP_STEPS'range loop
            div  := d;
            tick := PERIOD * 2 ** div;
            test_no_hold;
            test_slave_nack;
            test_hold_in_byte;
            test_hold_in_master_ack;
            test_hold_after_ack;
            test_release_near_edge;
            test_arbitration;
        end loop;

        -- Verdict
        sb.finish("I2C_STRETCH_TB");
        wait;
    end process;

end architecture sim;
