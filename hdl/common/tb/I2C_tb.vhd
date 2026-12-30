-- Self-checking test of the I2C peripheral as slave and as master
-- The bus is a real open-drain wired-AND of the peripheral and the bench masters
-- I2C_stretch_tb covers what needs an answering slave: SCL held low, both acknowledge directions, and arbitration

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.i2c_bfm_pkg.all;
use work.skew_pkg.all;

entity I2C_tb is
end entity I2C_tb;

architecture sim of I2C_tb is

    -- === Constants ===
    -- Peripheral clock period
    constant PERIOD : time := 100 ns;

    -- Bus phase, three per bit, for fast and standard mode; no multiple of the clock, so the edges drift
    constant T      : time := 2033 ns;
    constant T_STD  : time := 8117 ns;

    -- Address of the slave under test
    constant SLAVE_ADDR : std_logic_vector(6 downto 0) := "1000010";

    -- === Signal declarations ===
    -- Clocks and reset
    signal smclk   : std_logic := '0';
    signal ClkMem  : std_logic := '0';
    signal resetn  : std_logic := '0';

    -- Interrupts
    signal irq_str  : std_logic;
    signal irq_spr  : std_logic;
    signal irq_msts : std_logic;
    signal irq_msps : std_logic;
    signal irq_marb : std_logic;
    signal irq_mtxe : std_logic;
    signal irq_mnr  : std_logic;
    signal irq_mxc  : std_logic;
    signal irq_sa   : std_logic;
    signal irq_stxe : std_logic;
    signal irq_sovf : std_logic;
    signal irq_snr  : std_logic;
    signal irq_sxc  : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Pins
    signal SDA_IN     : std_logic;
    signal SDA_OUT    : std_logic;
    signal SDA_DIR    : std_logic;
    signal SDA_REN    : std_logic;
    signal SDA_REN_in : std_logic := '0';
    signal SCL_IN     : std_logic;
    signal SCL_OUT    : std_logic;
    signal SCL_DIR    : std_logic;
    signal SCL_REN    : std_logic;
    signal SCL_REN_in : std_logic := '0';

    -- First bus master of the bench
    signal i2cm : i2c_master_t := I2C_MASTER_IDLE;

    -- Other bus clock; period 0 selects smclk
    signal mem_per     : time      := 0 ns;
    signal clk_mem_alt : std_logic := '0';

    -- Second bus master
    type nat_arr is array (natural range <>) of natural;
    signal i2cb       : i2c_master_t := I2C_MASTER_IDLE;
    signal slave_go   : boolean      := false;
    signal slave_done : boolean      := false;

    -- Interrupt lines, and a switch that stops smclk
    signal irqs       : std_logic_vector(12 downto 0);
    signal smclk_on   : boolean      := true;

    -- Times each flag was seen, met by a clear as it set, and lost by that clear
    signal n_seen     : nat_arr(12 downto 0) := (others => 0);
    signal n_met      : nat_arr(12 downto 0) := (others => 0);
    signal n_lost     : nat_arr(12 downto 0) := (others => 0);

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Interrupt counters and second bus master ===
    -- All interrupts in the bit order of the status register
    irqs <= irq_sa & irq_stxe & irq_sovf & irq_snr & irq_sxc & irq_msts & irq_msps & irq_marb & irq_mtxe & irq_mnr
            & irq_mxc & irq_str & irq_spr;

    -- Counts how often each flag is seen, met by a clear and lost
    count_proc : process(ClkMem)
        variable seen : std_logic_vector(12 downto 0) := (others => '0');
        variable was  : std_logic_vector(12 downto 0) := (others => '0');
        variable met  : std_logic_vector(12 downto 0) := (others => '0');
    begin
        if rising_edge(ClkMem) then
            was  := seen;
            seen := irqs;
            for i in irqs'range loop
                if irqs(i) = '1' and was(i) = '0' then
                    n_seen(i) <= n_seen(i) + 1;
                end if;
                if met(i) = '1' and irqs(i) = '0' then
                    n_lost(i) <= n_lost(i) + 1;
                end if;
                met(i) := '0';
                if pbus.en_mem = '0' and pbus.wen(0) = '0' and pbus.write_data(i) = '1' and irqs(i) = '1'
                    and to_integer(unsigned(pbus.addr_periph)) = RegSlotI2CxSR then
                    if was(i) = '1' then
                        seen(i) := '0';
                    else
                        met(i)   := '1';
                        n_met(i) <= n_met(i) + 1;
                    end if;
                end if;
            end loop;
        end if;
    end process;

    -- One slave read that ends in a NACK
    slave_read_proc : process
        variable ackbit : std_logic;
        variable b      : std_logic_vector(7 downto 0);
    begin
        wait until slave_go;
        slave_done <= false;
        i2c_start(i2cb, T);
        i2c_byte(i2cb, SLAVE_ADDR & '1', T);
        i2c_get_ack(i2cb, SDA_IN, ackbit, T);
        i2c_read_byte(i2cb, SDA_IN, SCL_IN, b, T);
        i2c_put_ack(i2cb, SCL_IN, '1', T);
        i2c_stop(i2cb, T);
        slave_done <= true;
    end process;

    -- Peripheral clock, which the bench can stop
    smclk <= not smclk after PERIOD / 2 when smclk = '1' or smclk_on;

    -- === Clocks, time limit and open-drain bus ===
    time_limit("I2C_TB", 150 ms);

    -- The bus clock must run freely: status and data cross into it
    ClkMem  <= smclk when mem_per = 0 ns else clk_mem_alt;
    clock_gen_adjustable(clk_mem_alt, mem_per);

    -- Open-drain bus with pull-ups
    SDA_IN <= '0' when (SDA_DIR = '1' or i2cm.sda_low = '1' or i2cb.sda_low = '1') else '1';
    SCL_IN <= '0' when (SCL_DIR = '1' or i2cm.scl_low = '1' or i2cb.scl_low = '1') else '1';

    -- === Device under test ===
    -- No generic map, because a netlist with skewed flops can stand in for the RTL
    dut : entity work.I2C
        port map (
            smclk       => smclk,
            resetn      => resetn,
            irq_str     => irq_str,
            irq_spr     => irq_spr,
            irq_msts    => irq_msts,
            irq_msps    => irq_msps,
            irq_marb    => irq_marb,
            irq_mtxe    => irq_mtxe,
            irq_mnr     => irq_mnr,
            irq_mxc     => irq_mxc,
            irq_sa      => irq_sa,
            irq_stxe    => irq_stxe,
            irq_sovf    => irq_sovf,
            irq_snr     => irq_snr,
            irq_sxc     => irq_sxc,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            SDA_IN      => SDA_IN,
            SDA_OUT     => SDA_OUT,
            SDA_DIR     => SDA_DIR,
            SDA_REN_in  => SDA_REN_in,
            SDA_REN     => SDA_REN,
            SCL_IN      => SCL_IN,
            SCL_OUT     => SCL_OUT,
            SCL_DIR     => SCL_DIR,
            SCL_REN_in  => SCL_REN_in,
            SCL_REN     => SCL_REN
        );

    -- === Tests ===
    -- Runs all test groups
    stim_proc : process
        variable rdw    : std_logic_vector(31 downto 0);
        variable ackbit : std_logic;
        variable rbyte  : std_logic_vector(7 downto 0);
        variable n0     : nat_arr(12 downto 0);
        variable rand   : random_gen;

        -- Control settings: slave or master on, clock stretching, and all interrupts
        constant CR_OFF           : std_logic_vector(31 downto 0) := x"00000000";
        constant CR_SLAVE         : std_logic_vector(31 downto 0) := x"00100000";
        constant CR_SLAVE_STRETCH : std_logic_vector(31 downto 0) := x"00140000";
        constant CR_SLAVE_IRQ     : std_logic_vector(31 downto 0) := x"00101FFF";
        constant CR_MASTER        : std_logic_vector(31 downto 0) := x"00200000";
        constant CR_MASTER_IRQ    : std_logic_vector(31 downto 0) := x"00205FFF";

        -- Commands, and the word that clears every status flag
        constant FCR_START    : std_logic_vector(31 downto 0) := x"00000004";
        constant FCR_STOP     : std_logic_vector(31 downto 0) := x"00000002";
        constant FCR_CONTINUE : std_logic_vector(31 downto 0) := x"00000008";
        constant FCR_READ     : std_logic_vector(31 downto 0) := x"00000001";
        constant ALL_FLAGS    : std_logic_vector(31 downto 0) := x"00001FFF";

        -- Clears all flags at random times, for a length or until the slave read ends
        procedure clear_storm(length : in time) is
            variable t_end : time := now + length;
        begin
            while now < t_end or (length = 0 ns and not slave_done) loop
                wait_rising(ClkMem, integer(rand.frac * 6.0));
                bus_write(ClkMem, pbus, RegSlotI2CxSR, ALL_FLAGS);
            end loop;
        end procedure;

        -- Stops smclk after d cycles; a changed level must come with its flag
        procedure stop_smclk(
            d     : in natural;
            level : in natural;
            flag  : in natural;
            was   : in std_logic) is
            variable r : std_logic_vector(31 downto 0);
        begin
            for i in 0 to d loop
                wait until smclk = '1';
            end loop;
            smclk_on <= false;
            wait for 6 * PERIOD;
            bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, r);
            sb.check_true("G14 I2CxSR bit " & integer'image(flag) & " is not late, SMCLK off after " & integer'image(d),
                          r(level) = was or r(flag) = '1');
            smclk_on <= true;
        end procedure;

        -- Checks how many times each selected flag was seen
        procedure check_seen(
            name : in string;
            bits : in std_logic_vector(12 downto 0);
            n    : in natural) is
        begin
            for i in bits'range loop
                if bits(i) = '1' then
                    sb.check_true(
                        "G13 " & name & ": I2CxSR bit " & integer'image(i) & " seen " & integer'image(n_seen(i) - n0(i))
                            & " times, events " & integer'image(n),
                        n_seen(i) - n0(i) = n);
                end if;
            end loop;
        end procedure;

        -- Clears every flag and turns the peripheral off
        procedure turn_off is
        begin
            bus_write(smclk, pbus, RegSlotI2CxSR, ALL_FLAGS);
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Group 1: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP 1: reset & defaults ===" severity note;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv("CR resets to 0", rdw(21 downto 0), (21 downto 0 => '0'));
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_slv("SR resets to 0 (idle bus)", rdw(15 downto 0), x"0000");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxAR, rdw);
            sb.check_slv("AR = default_SAD (0)", rdw(6 downto 0), "0000000");

            sb.check_bit("SDA released at reset", SDA_DIR, '0');
            sb.check_bit("SCL released at reset", SCL_DIR, '0');
            sb.check_bit("irq_str low at reset", irq_str, '0');
            sb.check_bit("irq_sa low at reset",  irq_sa,  '0');

            SDA_REN_in <= '1';
            SCL_REN_in <= '1';
            wait for 1 ns;
            sb.check_bit("SDA_REN passthrough", SDA_REN, '1');
            sb.check_bit("SCL_REN passthrough", SCL_REN, '1');
            SDA_REN_in <= '0';
            SCL_REN_in <= '0';
        end procedure;

        -- Group 2: register read and write
        procedure test_registers is
        begin
            report "=== GROUP 2: register R/W ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, x"002ABCDE");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv("CR 22-bit readback", rdw(21 downto 0), "10" & x"ABCDE");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);

            -- The transmit register can be written only with the master enabled
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_MASTER);
            bus_write(smclk, pbus, RegSlotI2CxMTX, x"00000099");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxMTX, rdw);
            sb.check_slv("MTX readback", rdw(7 downto 0), x"99");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
            bus_write(smclk, pbus, RegSlotI2CxSTX, x"00000066");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSTX, rdw);
            sb.check_slv("STX readback", rdw(7 downto 0), x"66");
            bus_write(smclk, pbus, RegSlotI2CxAR, (31 downto 7 => '0') & SLAVE_ADDR);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxAR, rdw);
            sb.check_slv("AR readback", rdw(6 downto 0), SLAVE_ADDR);
            bus_write(smclk, pbus, RegSlotI2CxAMR, x"00000000");
        end procedure;

        -- Group 2b: byte lanes, unused bits and dropped writes
        procedure test_byte_lanes is
        begin
            report "=== GROUP 2b: lanes, masks and gated writes ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
            bus_write_lanes(smclk, pbus, RegSlotI2CxCR, "1110", x"00FFFFFF");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv(
                "CR lane 0 alone moves bits 7:0",
                rdw(21 downto 0),
                (21 downto 8 => '0') & x"FF");
            bus_write_lanes(smclk, pbus, RegSlotI2CxCR, "1101", x"00FFFFFF");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv(
                "CR lane 1 alone moves bits 15:8",
                rdw(21 downto 0),
                (21 downto 16 => '0') & x"FFFF");
            bus_write_lanes(smclk, pbus, RegSlotI2CxCR, "1011", x"00FFFFFF");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv(
                "CR lane 2 alone moves bits 21:16",
                rdw(21 downto 0),
                (21 downto 0 => '1'));
            bus_write_lanes(smclk, pbus, RegSlotI2CxCR, "0111", x"00000000");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv(
                "CR lane 3 implements nothing and changes nothing",
                rdw(21 downto 0),
                (21 downto 0 => '1'));
            bus_write(smclk, pbus, RegSlotI2CxCR, x"FFFFFFFF");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxCR, rdw);
            sb.check_slv("CR drops the write above bit 21", rdw, x"003FFFFF");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);

            -- Registers that read 0
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxFCR, rdw);
            sb.check_slv("FCR is write-1-only and reads 0", rdw, x"00000000");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxMRX, rdw);
            sb.check_slv("MRX reads 0 before any master receive", rdw, x"00000000");

            -- Address mask
            bus_write(smclk, pbus, RegSlotI2CxAMR, x"FFFFFFFF");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxAMR, rdw);
            sb.check_slv("AMR readback, seven bits wide", rdw, x"0000007F");
            bus_write(smclk, pbus, RegSlotI2CxAMR, x"00000000");

            -- A transmit write is dropped while the master is off, as it also starts a byte
            bus_write(smclk, pbus, RegSlotI2CxMTX, x"000000A5");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxMTX, rdw);
            sb.check_slv("MTX write is dropped while MEN = 0", rdw(7 downto 0), x"99");

            bus_write(smclk, pbus, RegSlotI2CxSR, ALL_FLAGS);
            bus_write(smclk, pbus, RegSlotI2CxAR, (31 downto 7 => '0') & SLAVE_ADDR);
        end procedure;

        -- Group 3: START and STOP detection
        procedure test_start_stop is
        begin
            report "=== GROUP 3: START/STOP detection ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);
            i2c_start(i2cm, T);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("START received flag (STR)", rdw(1), '1');
            sb.check_bit("bus state active (BS)",     rdw(15), '1');
            i2c_stop(i2cm, T);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("STOP received flag (SPR)", rdw(0), '1');
            sb.check_bit("bus state idle (BS)",      rdw(15), '0');

            -- Clear both flags
            bus_write(smclk, pbus, RegSlotI2CxSR, x"00000003");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("STR cleared", rdw(1), '0');
            sb.check_bit("SPR cleared", rdw(0), '0');
        end procedure;

        -- Group 4: slave receive
        procedure test_slave_receive is
        begin
            report "=== GROUP 4: slave receive ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxAR, (31 downto 7 => '0') & SLAVE_ADDR);
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);

            -- Address with the write bit
            i2c_start(i2cm, T);
            i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '0', ackbit, T);
            sb.check_bit("slave ACKs its address", ackbit, '0');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("slave addressed flag (SA)", rdw(12), '1');
            sb.check_bit("slave transmitter mode off (write)", rdw(13), '0');

            -- Data byte
            i2c_write_byte(i2cm, SDA_IN, x"5A", ackbit, T);
            sb.check_bit("slave ACKs data byte", ackbit, '0');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("slave transfer complete (SXC)", rdw(8), '1');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSRX, rdw);
            sb.check_slv("slave received data 0x5A", rdw(7 downto 0), x"5A");
            i2c_stop(i2cm, T);

            -- Clear the slave flags
            bus_write(smclk, pbus, RegSlotI2CxSR, x"00001100");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Group 5: another address
        procedure test_other_address is
        begin
            report "=== GROUP 5: wrong address ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);
            i2c_start(i2cm, T);
            i2c_write_byte(i2cm, SDA_IN, "1010101" & '0', ackbit, T);
            sb.check_bit("no ACK for wrong address", ackbit, '1');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("SA stays clear for wrong address", rdw(12), '0');
            i2c_stop(i2cm, T);
            bus_write(smclk, pbus, RegSlotI2CxSR, x"00000003");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Group 6: interrupt enable, flag and clear
        procedure test_interrupts is
        begin
            report "=== GROUP 6: interrupts ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, x"00100002");
            i2c_start(i2cm, T);
            sb.check_bit("irq_str asserted (STR & STRIE)", irq_str, '1');
            bus_write(smclk, pbus, RegSlotI2CxSR, x"00000002");
            sb.check_bit("irq_str cleared", irq_str, '0');
            i2c_stop(i2cm, T);
            bus_write(smclk, pbus, RegSlotI2CxSR, x"00000003");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Group 7: master transmit with no slave on the bus
        procedure test_master_transmit is
        begin
            report "=== GROUP 7: master transmit ===" severity note;
            i2cm <= I2C_MASTER_IDLE;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_MASTER);

            -- Send a START
            bus_write(smclk, pbus, RegSlotI2CxFCR, FCR_START);
            wait for 40 * PERIOD;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("master controls bus (MCB)", rdw(14), '1');
            sb.check_bit("master START sent (MSTS)",  rdw(7), '1');

            -- Send a byte
            bus_write(smclk, pbus, RegSlotI2CxMTX, x"000000C3");
            wait for 120 * PERIOD;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("master transfer complete (MXC)", rdw(2), '1');
            sb.check_bit("master saw NACK (no slave)",     rdw(3), '1');

            -- Send a STOP
            bus_write(smclk, pbus, RegSlotI2CxFCR, FCR_STOP);
            wait for 60 * PERIOD;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("master STOP sent (MSPS)", rdw(6), '1');
            sb.check_bit("master released bus (MCB=0)", rdw(14), '0');
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Group 8: slave receive and another address, in standard mode
        procedure test_standard_mode is
        begin
            report "=== GROUP 8: slave receive and mismatch, standard-mode ratio ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxAR, (31 downto 7 => '0') & SLAVE_ADDR);
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);

            i2c_start(i2cm, T_STD);
            i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '0', ackbit, T_STD);
            sb.check_bit("G8 slave ACKs its address at ratio 244", ackbit, '0');
            i2c_write_byte(i2cm, SDA_IN, x"3C", ackbit, T_STD);
            sb.check_bit("G8 slave ACKs the data byte", ackbit, '0');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSRX, rdw);
            sb.check_slv("G8 SRX holds 0x3C", rdw(7 downto 0), x"3C");
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G8 slave transfer complete (SXC)", rdw(8), '1');
            i2c_stop(i2cm, T_STD);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G8 STOP received (SPR)", rdw(0), '1');
            sb.check_bit("G8 bus idle after STOP (BS)", rdw(15), '0');
            bus_write(smclk, pbus, RegSlotI2CxSR, ALL_FLAGS);

            -- Another address
            i2c_start(i2cm, T_STD);
            i2c_write_byte(i2cm, SDA_IN, "1010101" & '0', ackbit, T_STD);
            sb.check_bit("G8 no ACK for the wrong address", ackbit, '1');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G8 SA stays clear for the wrong address", rdw(12), '0');
            i2c_stop(i2cm, T_STD);
            turn_off;
        end procedure;

        -- Group 9: repeated START, then slave transmit
        procedure test_slave_transmit is
        begin
            report "=== GROUP 9: repeated START and slave transmit ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxSTX, x"000000A7");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);

            -- Write phase
            i2c_start(i2cm, T);
            i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '0', ackbit, T);
            sb.check_bit("G9 address ACK (write phase)", ackbit, '0');
            i2c_write_byte(i2cm, SDA_IN, x"11", ackbit, T);
            sb.check_bit("G9 data ACK (write phase)", ackbit, '0');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSRX, rdw);
            sb.check_slv("G9 SRX holds the written byte", rdw(7 downto 0), x"11");
            bus_write(smclk, pbus, RegSlotI2CxSR, ALL_FLAGS);

            -- Repeated START on a busy bus
            i2c_restart(i2cm, SCL_IN, T);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G9 repeated START seen (STR)", rdw(1), '1');
            sb.check_bit("G9 bus still active across the repeated START (BS)", rdw(15), '1');

            -- Read phase, ended by a NACK
            i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '1', ackbit, T);
            sb.check_bit("G9 address ACK (read phase)", ackbit, '0');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G9 slave addressed (SA)", rdw(12), '1');
            sb.check_bit("G9 slave transmitter mode (STM)", rdw(13), '1');

            i2c_read_byte(i2cm, SDA_IN, SCL_IN, rbyte, T);
            sb.check_slv("G9 slave transmits I2CxSTX", rbyte, x"A7");
            i2c_put_ack(i2cm, SCL_IN, '1', T);
            i2c_stop(i2cm, T);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G9 STOP received after the read (SPR)", rdw(0), '1');
            turn_off;
        end procedure;

        -- Group 10: clock stretching
        procedure test_stretching is
        begin
            report "=== GROUP 10: clock stretching ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE_STRETCH);

            -- Stretch after the address, until software continues
            i2c_start(i2cm, T);
            i2c_byte_st(i2cm, SCL_IN, SLAVE_ADDR & '0', T);
            wait for 4 * PERIOD;
            sb.check_bit("G10 slave stretches SCL in the address ACK state", SCL_DIR, '1');
            bus_write(smclk, pbus, RegSlotI2CxFCR, FCR_CONTINUE);
            wait for 8 * PERIOD;
            sb.check_bit("G10 slave releases SCL after I2CSC", SCL_DIR, '0');
            i2c_get_ack_st(i2cm, SDA_IN, SCL_IN, ackbit, T);
            sb.check_bit("G10 address ACK under stretching", ackbit, '0');

            -- Stretch after the data byte
            i2c_byte_st(i2cm, SCL_IN, x"5A", T);
            wait for 4 * PERIOD;
            sb.check_bit("G10 slave stretches SCL in the data ACK state", SCL_DIR, '1');
            bus_write(smclk, pbus, RegSlotI2CxFCR, FCR_CONTINUE);
            wait for 8 * PERIOD;
            i2c_get_ack_st(i2cm, SDA_IN, SCL_IN, ackbit, T);
            sb.check_bit("G10 data ACK under stretching", ackbit, '0');
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSRX, rdw);
            sb.check_slv("G10 SRX holds 0x5A", rdw(7 downto 0), x"5A");
            i2c_stop(i2cm, T);
            turn_off;
        end procedure;

        -- Group 11: a spike on SDA is not a START
        procedure test_spike is
        begin
            report "=== GROUP 11: spike rejection (new sampler only) ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);
            bus_write(smclk, pbus, RegSlotI2CxSR, ALL_FLAGS);

            -- Let the clear finish
            wait for 20 * PERIOD;

            -- Spike
            i2cm.sda_low <= '1';
            wait for 30 ns;
            i2cm.sda_low <= '0';
            wait for 20 * PERIOD;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G11 a 30 ns SDA spike is not a START (STR)", rdw(1), '0');
            sb.check_bit("G11 a 30 ns SDA spike does not claim the bus (BS)", rdw(15), '0');

            -- A real START is still seen
            i2c_start(i2cm, T);
            wait for 8 * PERIOD;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G11 a real START after the spike still sets STR", rdw(1), '1');
            i2c_stop(i2cm, T);
            turn_off;
        end procedure;

        -- Sends a byte and clears flags after d thirds of a clock from its last SCL edge
        procedure send_byte_and_clear(
            d     : in natural;
            data  : in std_logic_vector(7 downto 0);
            flags : in std_logic_vector(31 downto 0)) is
            variable t0 : time;
        begin
            for i in 7 downto 1 loop
                i2c_bit(i2cm, data(i), T);
            end loop;
            i2cm.sda_low <= not data(0);
            wait for T;
            i2cm.scl_low <= '0';
            wait for T;

            -- The byte ends shortly after this edge
            i2cm.scl_low <= '1';
            t0 := now;
            wait for d * PERIOD / 3;
            bus_write(ClkMem, pbus, RegSlotI2CxSR, flags);
            wait for maximum(0 ns, t0 + T - now);
            i2c_get_ack(i2cm, SDA_IN, ackbit, T);
        end procedure;

        -- Group 12: a clear around the end of the next byte; the byte or an overflow must show
        procedure test_clear_at_byte_end is
            variable good    : boolean;
            variable kept    : boolean;
            variable overrun : boolean;
        begin
            report "=== GROUP 12: an I2CSXC clear around the end of the next byte ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE_IRQ);
            for k in 0 to 4 loop
                -- Bus clock from faster to slower than smclk
                mem_per <= PERIOD / 4 * 2 ** k + 300 ps;
                kept    := false;
                overrun := false;
                good    := true;
                i2c_start(i2cm, T);
                i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '0', ackbit, T);

                -- Move the clear of the complete flag over the end of a byte
                for d in 0 to 40 loop
                    bus_write(ClkMem, pbus, RegSlotI2CxSR, ALL_FLAGS);
                    i2c_write_byte(i2cm, SDA_IN, x"C3", ackbit, T);
                    rbyte := std_logic_vector(to_unsigned(d, 8));
                    send_byte_and_clear(d, rbyte, x"00000100");
                    bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, rdw);
                    kept    := kept or rdw(8) = '1';
                    overrun := overrun or rdw(10) = '1';
                    good    := good and (rdw(8) or rdw(10)) = '1';
                    bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSRX, rdw);
                    good := good and rdw(7 downto 0) = rbyte;
                end loop;

                -- The same with the clear of the overflow flag
                for d in 0 to 40 loop
                    send_byte_and_clear(d, x"00", x"00000400");
                end loop;
                i2c_stop(i2cm, T);
                sb.check_true("G12 every byte sets either I2CSXC or I2CSOVF, ratio " & integer'image(k), good);
                sb.check_true("G12 the sweep covers both sides, ratio " & integer'image(k), kept and overrun);
            end loop;
            mem_per <= 0 ns;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Slave read under a storm of clears
        procedure storm_slave_read(k : in natural) is
        begin
            bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_SLAVE_IRQ);
            bus_write(ClkMem, pbus, RegSlotI2CxSR, ALL_FLAGS);
            wait for 40 * PERIOD;
            n0       := n_seen;
            slave_go <= true, false after 1 ns;
            wait until not slave_done for 1 ns;
            clear_storm(0 ns);
            clear_storm(60 * PERIOD);
            check_seen("slave read, ratio " & integer'image(k), "1001100000011", 1);
            check_seen("slave read, ratio " & integer'image(k), "0100000000000", 2);
        end procedure;

        -- Master write under a storm of clears
        procedure storm_master_write(k : in natural) is
        begin
            bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_MASTER_IRQ);
            clear_storm(60 * PERIOD);
            n0 := n_seen;
            bus_write(ClkMem, pbus, RegSlotI2CxFCR, FCR_START);
            clear_storm(60 * PERIOD);
            bus_write(ClkMem, pbus, RegSlotI2CxMTX, x"000000C3");
            clear_storm(200 * PERIOD);
            bus_write(ClkMem, pbus, RegSlotI2CxFCR, FCR_STOP);
            clear_storm(100 * PERIOD);
            check_seen("master write, ratio " & integer'image(k), "0000011011111", 1);
        end procedure;

        -- Lost arbitration under a storm of clears: another master holds SDA low
        procedure storm_lost_arbitration(k : in natural) is
        begin
            n0 := n_seen;
            bus_write(ClkMem, pbus, RegSlotI2CxFCR, FCR_START);
            clear_storm(60 * PERIOD);
            i2cm.sda_low <= '1';
            bus_write(ClkMem, pbus, RegSlotI2CxMTX, x"000000FF");
            clear_storm(80 * PERIOD);
            i2cm.sda_low <= '0';
            clear_storm(80 * PERIOD);
            check_seen("lost arbitration, ratio " & integer'image(k), "0000011110000", 1);
        end procedure;

        -- Group 13: clears at random times; every event is seen exactly once
        procedure test_clear_storm is
        begin
            report "=== GROUP 13: every flag event is seen once, whatever the clears ===" severity note;
            for k in 0 to 4 loop
                mem_per <= PERIOD / 4 * 2 ** k + 300 ps;
                wait for 10 * PERIOD;
                for n in 0 to 11 loop
                    -- New delays in the netlist
                    skew_draw <= skew_draw + 1;
                    storm_slave_read(k);
                    storm_master_write(k);
                    storm_lost_arbitration(k);
                end loop;
            end loop;
            mem_per <= 0 ns;
            wait for 10 * PERIOD;

            -- Each flag must have met a clear, and none may be lost
            for i in irqs'range loop
                sb.check_true(
                    "G13 I2CxSR bit " & integer'image(i) & ": " & integer'image(n_met(i)) & " events met a clear, lost "
                        & integer'image(n_lost(i)),
                    n_met(i) > 0 and n_lost(i) = 0);
            end loop;
        end procedure;

        -- Group 14: smclk stops around a START, a STOP and the end of a master STOP
        procedure test_clock_stop is
        begin
            report "=== GROUP 14: SMCLK stops around an event ===" severity note;
            mem_per <= PERIOD / 4 + 300 ps;
            wait for 10 * PERIOD;
            for d in 0 to 12 loop
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_OFF);
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_SLAVE_IRQ);
                bus_write(ClkMem, pbus, RegSlotI2CxSR, ALL_FLAGS);
                wait for 10 * PERIOD;
                n0 := n_seen;

                -- START
                i2cm.sda_low <= '1';
                stop_smclk(d, 15, 1, '0');
                wait for T;
                i2cm.scl_low <= '1';
                wait for T;
                bus_write(ClkMem, pbus, RegSlotI2CxSR, ALL_FLAGS);
                i2cm.scl_low <= '0';
                wait for T;

                -- STOP
                i2cm.sda_low <= '0';
                stop_smclk(d, 15, 0, '1');
                wait for T;
                check_seen("a stop of SMCLK", "0000000000011", 1);

                -- Master STOP
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_MASTER_IRQ);
                bus_write(ClkMem, pbus, RegSlotI2CxFCR, FCR_START);
                bus_write(ClkMem, pbus, RegSlotI2CxMTX, x"000000C3");
                wait for 250 * PERIOD;
                n0 := n_seen;
                bus_write(ClkMem, pbus, RegSlotI2CxFCR, FCR_STOP);
                stop_smclk(2 * d, 14, 6, '1');
                wait for 100 * PERIOD;
                check_seen("a stop of SMCLK", "0000001000000", 1);
            end loop;
            mem_per <= 0 ns;
            wait for 10 * PERIOD;
        end procedure;

        -- Group 15: the NACK flag follows the last acknowledge bit, and a disabled slave flags nothing
        procedure test_flag_hold is
        begin
            report "=== GROUP 15: the NACK flag, and START and STOP with the slave off ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);
            bus_write(smclk, pbus, RegSlotI2CxSR, ALL_FLAGS);
            slave_go <= true, false after 1 ns;
            wait until slave_done;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G15 the NACK sets I2CSNR", rdw(9), '1');
            i2c_start(i2cm, T);
            i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '1', ackbit, T);
            wait for T;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G15 the next ACK clears I2CSNR", rdw(9), '0');
            sb.check_slv("G15 I2CSTR and I2CSPR are set", rdw(1 downto 0), "11");

            -- The START and STOP flags stay clear while the slave is off
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_slv("G15 both are clear once the slave is off", rdw(1 downto 0), "00");
            i2c_stop(i2cm, T);
            i2c_start(i2cm, T);
            i2c_stop(i2cm, T);
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_SLAVE);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_slv("G15 a START and a STOP while it was off set nothing", rdw(1 downto 0), "00");
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

        -- Group 16: one write that swaps the enables keeps the bus state, and turning both off clears it
        procedure test_enable_swap is
            variable to_slave  : natural := 0;
            variable to_master : natural := 0;
            variable no_ack    : natural := 0;
            variable not_off   : natural := 0;
            variable stopped   : natural := 0;
        begin
            report "=== GROUP 16: swap of the enables while another master holds the bus ===" severity note;
            for n in 0 to 39 loop
                -- New delays in the netlist; bus clock faster and slower than smclk
                skew_draw <= skew_draw + 1;
                mem_per   <= PERIOD / 4 * 2 ** (n mod 5) + 300 ps;
                wait for 10 * PERIOD;
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_MASTER);
                wait for 4 * PERIOD;

                -- Master to slave between the START and the next fall of SCL: the slave must still see its address
                i2cm.sda_low <= '1';
                wait for T;
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_SLAVE);
                wait for T;
                bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, rdw);
                if rdw(15) = '0' then
                    to_slave := to_slave + 1;
                end if;
                i2cm.scl_low <= '1';
                wait for T;
                i2c_write_byte(i2cm, SDA_IN, SLAVE_ADDR & '0', ackbit, T);
                if ackbit /= '0' then
                    no_ack := no_ack + 1;
                end if;

                -- Slave to master
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_MASTER);
                wait for T;
                bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, rdw);
                if rdw(15) = '0' then
                    to_master := to_master + 1;
                end if;

                -- Both off for one write, then with smclk stopped; a status read may be one read late
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_OFF);
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_SLAVE);
                bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, rdw);
                bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, rdw);
                if rdw(15) = '1' then
                    not_off := not_off + 1;
                end if;
                i2c_restart(i2cm, SCL_IN, T);
                smclk_on <= false;
                wait for 2 * PERIOD;
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_OFF);
                wait for 6 * PERIOD;
                bus_read(ClkMem, pbus, rdata_out, RegSlotI2CxSR, rdw);
                if rdw(15) = '1' then
                    stopped := stopped + 1;
                end if;
                smclk_on <= true;
                i2c_stop(i2cm, T);
            end loop;
            mem_per <= 0 ns;
            wait for 10 * PERIOD;
            sb.check_true("G16 I2CBS lost, master to slave: " & integer'image(to_slave) & " of 40", to_slave = 0);
            sb.check_true("G16 I2CBS lost, slave to master: " & integer'image(to_master) & " of 40", to_master = 0);
            sb.check_true("G16 address missed after a swap: " & integer'image(no_ack) & " of 40", no_ack = 0);
            sb.check_true("G16 I2CBS kept over a disable: " & integer'image(not_off) & " of 40", not_off = 0);
            sb.check_true("G16 I2CBS kept over a disable with SMCLK stopped: " & integer'image(stopped) & " of 40", stopped = 0);
        end procedure;

        -- Group 17: a START waits for the synchronizer, because the first pulse of the master clock may be too short
        procedure test_start_delay is
            variable t0    : time;
            variable early : natural := 0;
        begin
            report "=== GROUP 17: the first pulses of the master clock start nothing ===" severity note;
            mem_per <= PERIOD / 4 + 300 ps;
            wait for 10 * PERIOD;
            for n in 0 to 39 loop
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_MASTER);
                bus_write(ClkMem, pbus, RegSlotI2CxFCR, FCR_START);
                t0 := now;
                if SDA_IN = '1' then
                    wait until SDA_IN = '0' for 20 * PERIOD;
                end if;
                if SDA_IN = '1' or now - t0 < PERIOD * 3 / 2 then
                    early := early + 1;
                end if;
                bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_OFF);
                wait for 10 * PERIOD;
            end loop;
            mem_per <= 0 ns;
            wait for 10 * PERIOD;
            sb.check_true("G17 STARTs on the first clock: " & integer'image(early) & " of 40", early = 0);
        end procedure;

        -- Group 18: every command waits for the synchronizer
        procedure test_command_delay is
            constant CR_MASTER_DIV8 : std_logic_vector(31 downto 0) := x"00206000";
            constant STEP           : time := 8 * PERIOD;
            variable early          : natural := 0;

            -- Writes a command and measures the time to the next edge on the bus
            procedure command(
                slot  : in natural;
                data  : in std_logic_vector(31 downto 0);
                least : in time;
                n     : in natural) is
                variable t0 : time;
            begin
                bus_write(ClkMem, pbus, slot, data);
                t0 := now;
                wait on SDA_IN, SCL_IN for 20 * STEP;
                if now - t0 < least or now - t0 >= 20 * STEP then
                    early := early + 1;
                end if;
                wait for 45 * STEP + n * PERIOD;
            end procedure;
        begin
            report "=== GROUP 18: commands do not act on the first clocks ===" severity note;
            mem_per <= PERIOD / 4 + 300 ps;
            wait for 10 * PERIOD;
            bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_MASTER_DIV8);
            for n in 0 to 7 loop
                skew_draw <= skew_draw + 1;
                command(RegSlotI2CxFCR, FCR_START, STEP * 3 / 2, n);
                command(RegSlotI2CxMTX, x"000000C3", STEP * 11 / 4, n);
                command(RegSlotI2CxFCR, FCR_READ, STEP * 11 / 4, n);
                command(RegSlotI2CxFCR, FCR_STOP, STEP * 11 / 4, n);
            end loop;
            bus_write(ClkMem, pbus, RegSlotI2CxCR, CR_OFF);
            mem_per <= 0 ns;
            wait for 10 * PERIOD;
            sb.check_true("G18 commands early or lost: " & integer'image(early) & " of 32", early = 0);
        end procedure;

        -- Group 19: a START written while another master holds the bus comes after its STOP
        procedure test_busy_start is
        begin
            report "=== GROUP 19: START on a busy bus ===" severity note;
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_MASTER);
            i2c_start(i2cm, T);
            bus_write(smclk, pbus, RegSlotI2CxFCR, FCR_START);
            wait for 20 * PERIOD;
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G19 no START on a busy bus", rdw(14), '0');
            i2c_stop(i2cm, T);
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit("G19 START after the STOP", rdw(14), '1');
            bus_write(smclk, pbus, RegSlotI2CxCR, CR_OFF);
        end procedure;

    begin
        -- Reset
        pbus <= PERIPH_BUS_IDLE;
        i2cm <= I2C_MASTER_IDLE;
        rand.seed(11, 11);
        reset_pulse(resetn, PERIOD, 4, 4);

        -- Tests; most need the address that an earlier one sets
        test_reset_values;
        test_registers;
        test_byte_lanes;
        test_start_stop;
        test_slave_receive;
        test_other_address;
        test_interrupts;
        test_master_transmit;
        test_standard_mode;
        test_slave_transmit;
        test_stretching;
        test_spike;
        test_clear_at_byte_end;
        test_clear_storm;
        test_clock_stop;
        test_flag_hold;
        test_enable_swap;
        test_start_delay;
        test_command_delay;
        test_busy_start;

        -- Verdict
        wait for 1 us;
        sb.finish("I2C_TB");
        wait;
    end process;

end architecture sim;
