-- VestaRV: GPIO testbench
-- Checks the registers, event tap, task inputs and pin interrupts of the GPIO peripheral
-- The alternate-function multiplexer is not tested here

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.MemoryMap.all;

entity GPIO_tb is
end entity GPIO_tb;

architecture sim of GPIO_tb is

    -- === Constants ===
    -- Clock period and pin count
    constant PERIOD   : time    := 20 ns;
    constant NUM_PINS : natural := 8;

    -- Slot of the task-pin register, which the memory map package does not hold
    constant RegSlotPxTASK : natural := 12;

    -- === Component declaration ===
    -- Component declaration, bound by default to the GPIO entity
    component GPIO is
        generic (
            num_pins       : natural;
            PadOUTPosLogic : boolean;
            PadDIRPosLogic : boolean;
            PadRENPosLogic : boolean;
            RstValPxOUT    : std_logic_vector(31 downto 0) := (others => '0');
            RstValPxDIR    : std_logic_vector(31 downto 0) := (others => '0');
            RstValPxSEL    : std_logic_vector(31 downto 0) := (others => '0');
            RstValPxREN    : std_logic_vector(31 downto 0) := (others => '0');
            RstValPxAFS    : std_logic_vector(31 downto 0) := (others => '0')
        );
        port (
            resetn      : in  std_logic;
            irq         : out std_logic_vector(num_pins - 1 downto 0);

            clk_mem     : in  std_logic;
            en          : in  std_logic;
            wen         : in  std_logic_vector(3 downto 0);
            write_data  : in  std_logic_vector(31 downto 0);
            read_data   : out std_logic_vector(31 downto 0);
            addr_periph : in  std_logic_vector(7 downto 2);

            prt_in      : in  std_logic_vector(num_pins - 1 downto 0);
            prt_out_out : out std_logic_vector(num_pins - 1 downto 0);
            prt_dir_out : out std_logic_vector(num_pins - 1 downto 0);
            prt_ren_out : out std_logic_vector(num_pins - 1 downto 0);

            PxOUT_out   : out std_logic_vector(num_pins - 1 downto 0);
            PxDIR_out   : out std_logic_vector(num_pins - 1 downto 0);
            PxREN_out   : out std_logic_vector(num_pins - 1 downto 0);
            PxSEL_out   : out std_logic_vector(num_pins - 1 downto 0);
            PxAFS_out   : out std_logic_vector(3 * num_pins - 1 downto 0);

            alt_func_out_in : in std_logic_vector(GPIO_NUM_AFS * num_pins - 1 downto 0);
            alt_func_dir_in : in std_logic_vector(GPIO_NUM_AFS * num_pins - 1 downto 0);
            alt_func_ren_in : in std_logic_vector(GPIO_NUM_AFS * num_pins - 1 downto 0);

            evt_edge_raw : out std_logic_vector(num_pins - 1 downto 0);
            task_outset  : in  std_logic := '0';
            task_outclr  : in  std_logic := '0'
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset, with the bus clock free-running because the tasks need no bus access
    signal clk     : std_logic := '0';
    signal clk_mem : std_logic;
    signal resetn  : std_logic := '0';

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- Interrupts and pads
    signal irq         : std_logic_vector(NUM_PINS - 1 downto 0);
    signal prt_in       : std_logic_vector(NUM_PINS - 1 downto 0) := (others => '0');
    signal prt_out_out  : std_logic_vector(NUM_PINS - 1 downto 0);
    signal prt_dir_out  : std_logic_vector(NUM_PINS - 1 downto 0);
    signal prt_ren_out  : std_logic_vector(NUM_PINS - 1 downto 0);

    -- Port registers seen outside the block
    signal PxOUT_out : std_logic_vector(NUM_PINS - 1 downto 0);
    signal PxDIR_out : std_logic_vector(NUM_PINS - 1 downto 0);
    signal PxREN_out : std_logic_vector(NUM_PINS - 1 downto 0);
    signal PxSEL_out : std_logic_vector(NUM_PINS - 1 downto 0);
    signal PxAFS_out : std_logic_vector(3 * NUM_PINS - 1 downto 0);

    -- Alternate-function inputs, unused here
    signal alt_func_out_in : std_logic_vector(GPIO_NUM_AFS * NUM_PINS - 1 downto 0) := (others => '0');
    signal alt_func_dir_in : std_logic_vector(GPIO_NUM_AFS * NUM_PINS - 1 downto 0) := (others => '0');
    signal alt_func_ren_in : std_logic_vector(GPIO_NUM_AFS * NUM_PINS - 1 downto 0) := (others => '0');

    -- Event tap and task inputs
    signal evt_edge_raw : std_logic_vector(NUM_PINS - 1 downto 0);
    signal task_outset  : std_logic := '0';
    signal task_outclr  : std_logic := '0';

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and time limit ===
    clock_gen(clk, PERIOD);
    time_limit("GPIO_TB", 20 ms);
    clk_mem <= clk;

    -- === Device under test ===
    dut : component GPIO
        generic map (
            num_pins       => NUM_PINS,
            PadOUTPosLogic => true,
            PadDIRPosLogic => false,
            PadRENPosLogic => false,
            RstValPxOUT    => (others => '0'),
            RstValPxDIR    => (others => '0'),
            RstValPxSEL    => (others => '0'),
            RstValPxREN    => (others => '0'),
            RstValPxAFS    => (others => '0')
        )
        port map (
            resetn          => resetn,
            irq             => irq,
            clk_mem         => clk_mem,
            en              => pbus.en_mem,
            wen             => pbus.wen,
            write_data      => pbus.write_data,
            read_data       => read_data,
            addr_periph     => pbus.addr_periph,
            prt_in          => prt_in,
            prt_out_out     => prt_out_out,
            prt_dir_out     => prt_dir_out,
            prt_ren_out     => prt_ren_out,
            PxOUT_out       => PxOUT_out,
            PxDIR_out       => PxDIR_out,
            PxREN_out       => PxREN_out,
            PxSEL_out       => PxSEL_out,
            PxAFS_out       => PxAFS_out,
            alt_func_out_in => alt_func_out_in,
            alt_func_dir_in => alt_func_dir_in,
            alt_func_ren_in => alt_func_ren_in,
            evt_edge_raw    => evt_edge_raw,
            task_outset     => task_outset,
            task_outclr     => task_outclr
        );

    -- === Tests ===
    -- Runs every test group in order
    stim_proc : process
        variable rdw : std_logic_vector(31 downto 0);

        -- Resets the peripheral with an idle bus and low pins
        procedure reset_bus is
        begin
            pbus        <= PERIPH_BUS_IDLE;
            task_outset <= '0';
            task_outclr <= '0';
            prt_in      <= (others => '0');
            reset_pulse(resetn, PERIOD);
        end procedure;

        -- Pulses both tasks on the same clock edge
        procedure pulse_both_tasks is
        begin
            wait until clk = '0';
            task_outset <= '1';
            task_outclr <= '1';
            wait until clk = '1';
            wait until clk = '0';
            task_outset <= '0';
            task_outclr <= '0';
        end procedure;

        -- Writes PxOUT on the same clock edge as a task pulse
        procedure coincident_out_write_task(
            out_word : std_logic_vector(31 downto 0);
            do_set   : std_logic;
            do_clr   : std_logic) is
        begin
            wait until clk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(RegSlotPxOUT, 6));
            pbus.write_data  <= out_word;
            pbus.wen         <= (others => '0');
            pbus.en_mem      <= '0';
            task_outset      <= do_set;
            task_outclr      <= do_clr;
            wait until clk = '1';
            wait until clk = '0';
            pbus.en_mem <= '1';
            pbus.wen    <= (others => '1');
            task_outset <= '0';
            task_outclr <= '0';
        end procedure;

        -- Drives the port and waits for the capture
        procedure pin_level(v : in std_logic_vector(NUM_PINS - 1 downto 0)) is
        begin
            wait until clk = '0';
            prt_in <= v;
            wait for 4 * PERIOD;
        end procedure;

        -- Clears interrupt flags and waits until the clear has taken effect
        procedure clear_if(mask : in std_logic_vector(31 downto 0)) is
        begin
            bus_write(clk, pbus, RegSlotPxIF, mask);
            wait for 3 * PERIOD;
        end procedure;

        -- Changes the edge select with the interrupts masked, then clears the flags
        procedure set_edge_select(ies : in std_logic_vector(31 downto 0)) is
        begin
            bus_write(clk, pbus, RegSlotPxIE,  x"00000000");
            bus_write(clk, pbus, RegSlotPxIES, ies);
            clear_if(x"000000FF");
        end procedure;

        -- Group G1: PxOUT, PxDIR and PxIN
        procedure test_out_dir_in is
        begin
            report "=== GROUP G1: PxOUT / PxDIR / PxIN regression ===" severity note;
            bus_write(clk, pbus, RegSlotPxOUT, x"000000A5");
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv("G1a: PxOUT write/readback (0xA5)", rdw(7 downto 0), x"A5");
            sb.check_slv("G1a: PxOUT_out mirrors PxOUT", PxOUT_out, x"A5");

            bus_write(clk, pbus, RegSlotPxDIR, x"000000C3");
            bus_read(clk, pbus, read_data, RegSlotPxDIR, rdw);
            sb.check_slv("G1b: PxDIR write/readback (0xC3)", rdw(7 downto 0), x"C3");
            sb.check_slv("G1b: PxDIR_out mirrors PxDIR", PxDIR_out, x"C3");

            prt_in <= x"96";
            wait for 2 * PERIOD;
            bus_read(clk, pbus, read_data, RegSlotPxIN, rdw);
            sb.check_slv("G1c: PxIN input-latch read (0x96)", rdw(7 downto 0), x"96");
            prt_in <= (others => '0');
            bus_write(clk, pbus, RegSlotPxOUT, x"00000000");
            wait for 2 * PERIOD;
        end procedure;

        -- Group G2: PxTASK register, one bit at a time
        procedure test_task_register is
        begin
            report "=== GROUP G2: PxTASK register (RW walking-1) ===" severity note;
            bus_read(clk, pbus, read_data, RegSlotPxTASK, rdw);
            sb.check_slv("G2a: PxTASK resets to 0", rdw(7 downto 0), x"00");

            for i in 0 to NUM_PINS - 1 loop
                bus_write(
                    clk,
                    pbus,
                    RegSlotPxTASK,
                    std_logic_vector(to_unsigned(2 ** i, 32)));
                bus_read(clk, pbus, read_data, RegSlotPxTASK, rdw);
                sb.check_slv("G2b: PxTASK walking-1 bit " & integer'image(i),
                             rdw(7 downto 0),
                             std_logic_vector(to_unsigned(2 ** i, 8)));
            end loop;
            bus_write(clk, pbus, RegSlotPxTASK, x"00000000");
        end procedure;

        -- Group G3: the tasks set and clear only the PxTASK pins
        procedure test_tasks is
        begin
            report "=== GROUP G3: task_outset / task_outclr basic ===" severity note;
            bus_write(clk, pbus, RegSlotPxOUT, x"000000B0");
            bus_write(clk, pbus, RegSlotPxTASK, x"0000000F");

            pulse_high(clk, task_outset);
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "G3a: task_outset sets PxOUT(3:0), leaves 7:4 (0xBF)",
                rdw(7 downto 0),
                x"BF");

            pulse_high(clk, task_outclr);
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "G3b: task_outclr clears PxOUT(3:0), leaves 7:4 (0xB0)",
                rdw(7 downto 0),
                x"B0");
        end procedure;

        -- Group G4: clear wins over set in the same cycle
        procedure test_both_tasks is
        begin
            report "=== GROUP G4: same-cycle set+clr -- CLR wins ===" severity note;
            bus_write(clk, pbus, RegSlotPxOUT, x"000000BF");
            pulse_both_tasks;
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "G4: coincident set+clr -> PxOUT(3:0) cleared, 7:4 untouched (0xB0)",
                rdw(7 downto 0),
                x"B0");
        end procedure;

        -- Group G5: a task wins its pins over a CPU write in the same cycle
        procedure test_task_against_write is
        begin
            report "=== GROUP G5: coincident CPU write + task pulse ===" severity note;
            bus_write(clk, pbus, RegSlotPxOUT, x"00000000");

            -- Write with a set task
            coincident_out_write_task(x"00000050", '1', '0');
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "G5a: coincident write(0x50)+task_outset -> 0x5F (task wins the set)",
                rdw(7 downto 0),
                x"5F");

            -- Write with a clear task
            coincident_out_write_task(x"000000FF", '0', '1');
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "G5b: coincident write(0xFF)+task_outclr -> 0xF0 (task wins the clear)",
                rdw(7 downto 0),
                x"F0");

            bus_write(clk, pbus, RegSlotPxTASK, x"00000000");
            bus_write(clk, pbus, RegSlotPxOUT,  x"00000000");
        end procedure;

        -- Group G6: event tap, which follows the pins and PxIES
        procedure test_event_tap is
        begin
            report "=== GROUP G6: evt_edge_raw (pre-mask edge-select tap) ===" severity note;
            bus_write(clk, pbus, RegSlotPxIES, x"00000000");
            prt_in <= x"A5";
            wait for 2 * PERIOD;
            sb.check_slv(
                "G6a: evt_edge_raw = prt_in xor PxIES (A5 xor 00 = A5)",
                evt_edge_raw,
                x"A5");

            bus_write(clk, pbus, RegSlotPxIES, x"000000FF");
            wait for 2 * PERIOD;
            sb.check_slv(
                "G6b: evt_edge_raw follows a PxIES change (A5 xor FF = 5A)",
                evt_edge_raw,
                x"5A");

            prt_in <= x"3C";
            wait for 2 * PERIOD;
            sb.check_slv(
                "G6c: evt_edge_raw follows a prt_in change (3C xor FF = C3)",
                evt_edge_raw,
                x"C3");

            -- The interrupt enable has no effect on the tap
            bus_write(clk, pbus, RegSlotPxIE, x"00000000");
            wait for 2 * PERIOD;
            sb.check_slv(
                "G6d: evt_edge_raw unaffected by PxIE=0x00 (masked)",
                evt_edge_raw,
                x"C3");
            bus_write(clk, pbus, RegSlotPxIE, x"000000FF");
            wait for 2 * PERIOD;
            sb.check_slv(
                "G6e: evt_edge_raw unaffected by PxIE=0xFF (enabled) -- pre-mask by construction",
                evt_edge_raw,
                x"C3");

            bus_write(clk, pbus, RegSlotPxIE,  x"00000000");
            bus_write(clk, pbus, RegSlotPxIES, x"00000000");
            prt_in <= (others => '0');
            wait for 2 * PERIOD;
        end procedure;

        -- Group G7: set, clear and toggle words of PxOUT
        procedure test_out_aliases is
        begin
            report "=== GROUP G7: PxOUT aliases, PxSEL/PxREN/PxAFS, PxIF ===" severity note;
            bus_write(clk, pbus, RegSlotPxOUT, x"00000000");

            -- Set word
            bus_write(clk, pbus, RegSlotPxOUTS, x"0000000F");
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv("G7a: PxOUTS sets the bits a 1 was written to", rdw(7 downto 0), x"0F");
            bus_write(clk, pbus, RegSlotPxOUTS, x"00000000");
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv("G7a: a 0 written to PxOUTS is a no-op", rdw(7 downto 0), x"0F");
            bus_read(clk, pbus, read_data, RegSlotPxOUTS, rdw);
            sb.check_slv("G7a: PxOUTS reads PxOUT", rdw(7 downto 0), x"0F");

            -- Clear word, which reads inverted
            bus_write(clk, pbus, RegSlotPxOUTC, x"00000003");
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv("G7b: PxOUTC clears the bits a 1 was written to", rdw(7 downto 0), x"0C");
            bus_read(clk, pbus, read_data, RegSlotPxOUTC, rdw);
            sb.check_slv("G7b: PxOUTC reads PxOUT INVERTED", rdw(7 downto 0), x"F3");

            -- Toggle word
            bus_write(clk, pbus, RegSlotPxOUTT, x"000000FF");
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "G7c: PxOUTT toggles every bit a 1 was written to",
                rdw(7 downto 0),
                x"F3");
            bus_write(clk, pbus, RegSlotPxOUTT, x"00000000");
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv("G7c: a 0 written to PxOUTT is a no-op", rdw(7 downto 0), x"F3");
            bus_read(clk, pbus, read_data, RegSlotPxOUTT, rdw);
            sb.check_slv("G7c: PxOUTT reads PxOUT", rdw(7 downto 0), x"F3");
            sb.check_slv("G7c: PxOUT_out follows the alias writes", PxOUT_out, x"F3");
            bus_write(clk, pbus, RegSlotPxOUT, x"00000000");
        end procedure;

        -- Group G7: select, resistor and alternate-function registers
        procedure test_select_registers is
        begin
            bus_write(clk, pbus, RegSlotPxSEL, x"0000005A");
            bus_read(clk, pbus, read_data, RegSlotPxSEL, rdw);
            sb.check_slv("G7d: PxSEL write/readback", rdw(7 downto 0), x"5A");
            sb.check_slv("G7d: PxSEL_out mirrors PxSEL", PxSEL_out, x"5A");
            bus_write(clk, pbus, RegSlotPxSEL, x"00000000");
            bus_write(clk, pbus, RegSlotPxREN, x"000000C3");
            bus_read(clk, pbus, read_data, RegSlotPxREN, rdw);
            sb.check_slv("G7d: PxREN write/readback", rdw(7 downto 0), x"C3");
            sb.check_slv("G7d: PxREN_out mirrors PxREN", PxREN_out, x"C3");
            bus_write(clk, pbus, RegSlotPxREN, x"00000000");

            -- PxAFS holds three bits for each pin, in a nibble
            bus_write(clk, pbus, RegSlotPxAFS, x"FFFFFFFF");
            bus_read(clk, pbus, read_data, RegSlotPxAFS, rdw);
            sb.check_slv("G7e: PxAFS drops nibble bit 3 on every pin", rdw, x"77777777");
            sb.check_slv(
                "G7e: PxAFS_out is the 3-bit-per-pin packing",
                PxAFS_out,
                (23 downto 0 => '1'));
            bus_write(clk, pbus, RegSlotPxAFS, x"00000000");
            bus_write_lanes(clk, pbus, RegSlotPxAFS, "1110", x"FFFFFFFF");
            bus_read(clk, pbus, read_data, RegSlotPxAFS, rdw);
            sb.check_slv("G7e: PxAFS lane 0 alone moves pins 0 and 1", rdw, x"00000077");
            bus_write_lanes(clk, pbus, RegSlotPxAFS, "0111", x"FFFFFFFF");
            bus_read(clk, pbus, read_data, RegSlotPxAFS, rdw);
            sb.check_slv("G7e: PxAFS lane 3 alone moves pins 6 and 7", rdw, x"77000077");
            bus_write(clk, pbus, RegSlotPxAFS, x"00000000");
        end procedure;

        -- Group G7: a pin edge sets the flag of an enabled pin, and a written 1 clears it
        procedure test_flags is
        begin
            prt_in <= (others => '0');
            bus_write(clk, pbus, RegSlotPxIES, x"00000000");
            bus_write(clk, pbus, RegSlotPxIE,  x"00000005");
            wait for 2 * PERIOD;
            prt_in <= x"0F";
            wait for 4 * PERIOD;
            bus_read(clk, pbus, read_data, RegSlotPxIF, rdw);
            sb.check_slv("G7f: PxIF sets only on the ENABLED pins", rdw(7 downto 0), x"05");
            sb.check_slv("G7f: irq is PxIF itself", irq, x"05");
            bus_write(clk, pbus, RegSlotPxIF, x"00000001");
            bus_read(clk, pbus, read_data, RegSlotPxIF, rdw);
            sb.check_slv(
                "G7f: a written 1 retires that flag and leaves the others",
                rdw(7 downto 0),
                x"04");
            bus_write(clk, pbus, RegSlotPxIF, x"000000FF");
            bus_read(clk, pbus, read_data, RegSlotPxIF, rdw);
            sb.check_slv("G7f: the rest retire too", rdw(7 downto 0), x"00");
            bus_write(clk, pbus, RegSlotPxIE, x"00000000");
            prt_in <= (others => '0');
            wait for 2 * PERIOD;

            -- An unmapped slot reads zero
            bus_write(clk, pbus, 13, x"FFFFFFFF");
            bus_read(clk, pbus, read_data, 13, rdw);
            sb.check_slv("G7g: an unmapped slot reads 0 and ignores writes", rdw, x"00000000");
        end procedure;

        -- Group G8: interrupt flags for both edges, the mask and the clear
        procedure test_edge_capture is
        begin
            report "=== GROUP G8: PxIF edge capture, both polarities ===" severity note;

            -- Rising edges
            set_edge_select(x"00000000");
            pin_level(x"00");
            clear_if(x"000000FF");
            bus_write(clk, pbus, RegSlotPxIE, x"000000FF");

            pin_level(x"01");
            sb.check_slv("G8a: PxIES=0, a rising edge on pin 0 sets PxIF(0)", irq, x"01");

            clear_if(x"000000FF");
            sb.check_slv("G8a: a written 1 retires the flag", irq, x"00");

            pin_level(x"00");
            sb.check_slv("G8b: PxIES=0, a falling edge sets nothing", irq, x"00");

            pin_level(x"01");
            sb.check_slv(
                "G8c: a second rising edge after the clear sets the flag again",
                irq,
                x"01");
            clear_if(x"000000FF");

            -- Falling edges
            set_edge_select(x"000000FF");
            bus_write(clk, pbus, RegSlotPxIE, x"000000FF");
            pin_level(x"00");
            clear_if(x"000000FF");
            pin_level(x"01");
            sb.check_slv("G8d: PxIES=1, a rising edge sets nothing", irq, x"00");
            pin_level(x"00");
            sb.check_slv("G8d: PxIES=1, the falling edge sets PxIF(0)", irq, x"01");
            clear_if(x"000000FF");

            -- Interrupt mask
            set_edge_select(x"00000000");
            pin_level(x"00");
            clear_if(x"000000FF");
            bus_write(clk, pbus, RegSlotPxIE, x"0000000A");
            pin_level(x"0F");
            sb.check_slv("G8e: PxIE masks the capture, only pins 1 and 3 flag", irq, x"0A");
            clear_if(x"00000002");
            sb.check_slv("G8e: the W1C retires only the bit written", irq, x"08");
            clear_if(x"000000FF");
            sb.check_slv("G8e: the rest retire", irq, x"00");

            bus_write(clk, pbus, RegSlotPxIE, x"00000000");
            pin_level(x"00");
            clear_if(x"000000FF");
        end procedure;

        -- Group G9: glitch rejection and fixed delay of the synchronous capture
        procedure test_capture_timing is
        begin
            report "=== GROUP G9: synchronous capture (glitch reject, fixed latency) ===" severity note;
            set_edge_select(x"00000000");
            bus_write(clk, pbus, RegSlotPxIE, x"000000FF");

            -- G9a: a glitch between two clock edges sets no flag
            wait until rising_edge(clk);
            wait for 1 ns;
            prt_in(0) <= '1';
            wait for PERIOD / 2;
            prt_in(0) <= '0';
            wait for 4 * PERIOD;
            sb.check_slv("G9a: a half-clock glitch sets no flag", irq, x"00");

            -- G9b: the flag comes three clock edges after the pin edge
            wait until rising_edge(clk);
            wait for 1 ns;
            prt_in(0) <= '1';
            wait until rising_edge(clk);
            wait for 1 ns;
            sb.check_bit("G9b: no flag 1 clk after the pin edge", irq(0), '0');
            wait until rising_edge(clk);
            wait for 1 ns;
            sb.check_bit("G9b: no flag 2 clk after the pin edge", irq(0), '0');
            wait until rising_edge(clk);
            wait for 1 ns;
            sb.check_bit("G9b: the flag is set 3 clk after the pin edge", irq(0), '1');

            bus_write(clk, pbus, RegSlotPxIE, x"00000000");
            pin_level(x"00");
            clear_if(x"000000FF");
        end procedure;

        -- Group G-NEG: negative control, one check that must fail
        procedure negative_control is
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            bus_write(clk, pbus, RegSlotPxOUT,  x"00000000");
            bus_write(clk, pbus, RegSlotPxTASK, x"0000000F");
            pulse_high(clk, task_outset);
            bus_read(clk, pbus, read_data, RegSlotPxOUT, rdw);
            sb.check_slv(
                "NEGATIVE CONTROL: wrong expected PxOUT after task_outset (must FAIL)",
                rdw(7 downto 0),
                x"00");
        end procedure;

    begin
        -- Reset
        reset_bus;

        -- Tests; most need the state that the one before leaves
        test_out_dir_in;
        test_task_register;
        test_tasks;
        test_both_tasks;
        test_task_against_write;
        test_event_tap;
        test_out_aliases;
        test_select_registers;
        test_flags;
        test_edge_capture;
        test_capture_timing;
        negative_control;

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.finish("GPIO_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
