-- VestaRV: GPIO port
-- Data, direction, resistor and alternate-function registers with per-pin edge interrupts. The register bits are
-- positive logic; the Pad*PosLogic generics give the pad polarity.
-- Alternate-function plane k of pin i is bit k * num_pins + i of the alt_func_* vectors. en and wen are active-low.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.gpio_regs_pkg.all;

entity GPIO is
    generic (
        -- Number of pins and alternate functions
        num_pins       : natural;
        NUM_AFS        : natural := 8;

        -- Pad polarity
        PadOUTPosLogic : boolean;
        PadDIRPosLogic : boolean;
        PadRENPosLogic : boolean;

        -- Register reset values
        RstValPxOUT    : std_logic_vector(31 downto 0) := (others => '0');
        RstValPxDIR    : std_logic_vector(31 downto 0) := (others => '0');
        RstValPxSEL    : std_logic_vector(31 downto 0) := (others => '0');
        RstValPxREN    : std_logic_vector(31 downto 0) := (others => '0');
        RstValPxAFS    : std_logic_vector(31 downto 0) := (others => '0')
    );
    port (
        -- Reset and pin interrupts
        resetn          : in  std_logic;
        irq             : out std_logic_vector(num_pins - 1 downto 0);

        -- Register bus
        clk_mem         : in  std_logic;
        en              : in  std_logic;
        wen             : in  std_logic_vector(3 downto 0);
        write_data      : in  std_logic_vector(31 downto 0);
        read_data       : out std_logic_vector(31 downto 0);
        addr_periph     : in  std_logic_vector(7 downto 2);

        -- Pads
        prt_in          : in  std_logic_vector(num_pins - 1 downto 0);
        prt_out_out     : out std_logic_vector(num_pins - 1 downto 0);
        prt_dir_out     : out std_logic_vector(num_pins - 1 downto 0);
        prt_ren_out     : out std_logic_vector(num_pins - 1 downto 0);

        -- Register values for use outside
        PxOUT_out       : out std_logic_vector(num_pins - 1 downto 0);
        PxDIR_out       : out std_logic_vector(num_pins - 1 downto 0);
        PxREN_out       : out std_logic_vector(num_pins - 1 downto 0);
        PxSEL_out       : out std_logic_vector(num_pins - 1 downto 0);
        PxAFS_out       : out std_logic_vector(3 * num_pins - 1 downto 0);

        -- Alternate function planes
        alt_func_out_in : in  std_logic_vector(NUM_AFS * num_pins - 1 downto 0);
        alt_func_dir_in : in  std_logic_vector(NUM_AFS * num_pins - 1 downto 0);
        alt_func_ren_in : in  std_logic_vector(NUM_AFS * num_pins - 1 downto 0);

        -- Event fabric
        evt_edge_raw    : out std_logic_vector(num_pins - 1 downto 0);
        task_outset     : in  std_logic := '0';
        task_outclr     : in  std_logic := '0'
    );
end GPIO;

architecture behavioral of GPIO is

    -- === Signal declarations ===
    -- Port registers
    signal PxOUT  : std_logic_vector(num_pins - 1 downto 0);
    signal PxDIR  : std_logic_vector(num_pins - 1 downto 0);
    signal PxSEL  : std_logic_vector(num_pins - 1 downto 0);
    signal PxREN  : std_logic_vector(num_pins - 1 downto 0);
    signal PxIES  : std_logic_vector(num_pins - 1 downto 0);
    signal PxIE   : std_logic_vector(num_pins - 1 downto 0);
    signal PxIF   : std_logic_vector(num_pins - 1 downto 0);
    signal PxTASK : std_logic_vector(num_pins - 1 downto 0);
    signal PxAFS  : std_logic_vector(3 * num_pins - 1 downto 0);

    -- Selected alternate function and pin edges
    signal af_out      : std_logic_vector(num_pins - 1 downto 0);
    signal af_dir      : std_logic_vector(num_pins - 1 downto 0);
    signal af_ren      : std_logic_vector(num_pins - 1 downto 0);
    signal prt_in_s2   : std_logic_vector(num_pins - 1 downto 0);
    signal prt_in_prev : std_logic_vector(num_pins - 1 downto 0);
    signal pin_edge    : std_logic_vector(num_pins - 1 downto 0);
    signal clr_if      : std_logic_vector(num_pins - 1 downto 0);

    -- Register file
    signal regs_q     : reg_arr_t;
    signal hw_rd_s    : reg_arr_t;
    signal hw_we_s    : reg_arr_t;
    signal hw_wdata_s : reg_arr_t;
    signal hw_set_s   : reg_arr_t;
    signal hw_clr_s   : reg_arr_t;
    signal w1c_s      : reg_arr_t;
    signal woset_s    : reg_arr_t;
    signal wot_s      : reg_arr_t;

    -- Output changes asked for by tasks
    signal task_set : word;
    signal task_clr : word;

    -- === Reset values ===
    -- Puts the reset generics into the register table
    function rstValOr return reg_arr_t is
        variable r : reg_arr_t := (others => (others => '0'));
    begin
        r(RegSlotPxOUT) := RstValPxOUT and IMPL(RegSlotPxOUT);
        r(RegSlotPxDIR) := RstValPxDIR and IMPL(RegSlotPxDIR);
        r(RegSlotPxSEL) := RstValPxSEL and IMPL(RegSlotPxSEL);
        r(RegSlotPxREN) := RstValPxREN and IMPL(RegSlotPxREN);
        r(RegSlotPxAFS) := RstValPxAFS and IMPL(RegSlotPxAFS);
        return r;
    end function;

    constant RSTVAL_OR_GPIO : reg_arr_t := rstValOr;

begin

    -- === Pins ===
    -- Register values for use outside
    PxOUT_out <= PxOUT;
    PxDIR_out <= PxDIR;
    PxREN_out <= PxREN;
    PxSEL_out <= PxSEL;
    PxAFS_out <= PxAFS;

    -- The register map fits one port width only
    assert num_pins = 8
        report "GPIO: the register description (hdl/common/regs/rdl/gpio.rdl) is the 8-pin port; num_pins must be 8"
        severity failure;

    -- Selects the alternate function of each pin
    af_plane_mux: process(
        PxAFS,
        alt_func_out_in,
        alt_func_dir_in,
        alt_func_ren_in)
        variable k : natural range 0 to NUM_AFS - 1;
    begin
        for i in 0 to num_pins - 1 loop
            k := to_integer(unsigned(PxAFS(3 * i + 2 downto 3 * i)));
            af_out(i) <= alt_func_out_in(k * num_pins + i);
            af_dir(i) <= alt_func_dir_in(k * num_pins + i);
            af_ren(i) <= alt_func_ren_in(k * num_pins + i);
        end loop;
    end process;

    -- Alternate function choice of each pin
    gen_afs: for i in 0 to num_pins - 1 generate
        PxAFS(3 * i + 2 downto 3 * i) <= regs_q(RegSlotPxAFS)(4 * i + 2 downto 4 * i);
    end generate;

    -- Register fields
    PxOUT  <= regs_q(RegSlotPxOUT)(num_pins - 1 downto 0);
    PxDIR  <= regs_q(RegSlotPxDIR)(num_pins - 1 downto 0);
    PxSEL  <= regs_q(RegSlotPxSEL)(num_pins - 1 downto 0);
    PxREN  <= regs_q(RegSlotPxREN)(num_pins - 1 downto 0);
    PxIES  <= regs_q(RegSlotPxIES)(num_pins - 1 downto 0);
    PxIE   <= regs_q(RegSlotPxIE)(num_pins - 1 downto 0);
    PxTASK <= regs_q(RegSlotPxTASK)(num_pins - 1 downto 0);

    -- Drives each pad from the port registers or the alternate function
    gen_port_logic: for i in 0 to num_pins - 1 generate
        -- Output value
        gen_prt_out_pos: if PadOUTPosLogic generate
            prt_out_out(i) <= PxOUT(i) when PxSEL(i) = '0' else af_out(i);
        end generate;
        gen_prt_out_neg: if not PadOUTPosLogic generate
            prt_out_out(i) <= not PxOUT(i) when PxSEL(i) = '0' else not af_out(i);
        end generate;

        -- Direction
        gen_prt_dir_pos: if PadDIRPosLogic generate
            prt_dir_out(i) <= PxDIR(i) when PxSEL(i) = '0' else af_dir(i);
        end generate;

        gen_prt_dir_neg: if not PadDIRPosLogic generate
            prt_dir_out(i) <= not PxDIR(i) when PxSEL(i) = '0' else not af_dir(i);
        end generate;

        -- Resistor enable
        gen_prt_ren_pos: if PadRENPosLogic generate
            prt_ren_out(i) <= PxREN(i) when PxSEL(i) = '0' else af_ren(i);
        end generate;
        gen_prt_ren_neg: if not PadRENPosLogic generate
            prt_ren_out(i) <= not PxREN(i) when PxSEL(i) = '0' else not af_ren(i);
        end generate;
    end generate;

    -- === Pin interrupts and events ===
    -- Pin level for the event fabric, inverted for falling edges
    evt_edge_raw <= prt_in xor PxIES;

    -- Interrupt of each pin
    irq <= PxIF;

    -- Synchronizes the pin inputs
    u_sync_prt_in : entity work.sync
        generic map (
            WIDTH => num_pins,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => prt_in,
            q      => prt_in_s2
        );

    -- Detects the selected edge of each pin
    gen_pin_edge: for i in 0 to num_pins - 1 generate
        pin_edge(i) <= (prt_in_s2(i) and not prt_in_prev(i)) when PxIES(i) = '0'
                  else (prt_in_prev(i) and not prt_in_s2(i));
    end generate;

    -- Interrupt flags
    if_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            prt_in_prev <= (others => '0');
            PxIF        <= (others => '0');
        elsif rising_edge(clk_mem) then
            prt_in_prev <= prt_in_s2;
            for i in 0 to num_pins - 1 loop
                -- a new edge wins over a same-cycle clear
                if pin_edge(i) = '1' and PxIE(i) = '1' then
                    PxIF(i) <= '1';
                elsif clr_if(i) = '1' then
                    PxIF(i) <= '0';
                end if;
            end loop;
        end if;
    end process;

    -- === Registers ===
    -- Register file
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NWORDS,
            RSTVAL      => RSTVAL,
            RSTVAL_OR   => RSTVAL_OR_GPIO,
            IMPL        => IMPL,
            W1C         => W1C,
            WOSET       => WOSET,
            WOT         => WOT,
            PULSE       => PULSE,
            RCLR        => RCLR,
            HWOWN       => HWOWN,
            STROBE_HOLD => false
        )
        port map (
            ClkMem      => clk_mem,
            resetn      => resetn,
            EnMemPeriph => en,
            WEn         => wen,
            MABPart     => addr_periph,
            wdata       => write_data,
            rdata_out   => read_data,
            regs        => regs_q,
            hw_rd       => hw_rd_s,
            hw_we       => hw_we_s,
            hw_wdata    => hw_wdata_s,
            hw_set      => hw_set_s,
            hw_clr      => hw_clr_s,
            w1c_hit     => w1c_s,
            woset_hit   => woset_s,
            wot_hit     => wot_s
        );

    -- Read values that do not come from storage
    hw_rd_s <= (
        RegSlotPxIN   => pad(prt_in_s2),
        RegSlotPxOUTS => pad(PxOUT),
        RegSlotPxOUTC => pad(not PxOUT),
        RegSlotPxOUTT => pad(PxOUT),
        RegSlotPxIF   => pad(PxIF),
        others        => (others => '0')
    );

    -- Pins that the set and clear tasks change
    task_set <= pad(PxTASK) when task_outset = '1' else (others => '0');
    task_clr <= pad(PxTASK) when task_outclr = '1' else (others => '0');

    -- Toggle register
    hw_we_s    <= (
        RegSlotPxOUT => wot_s(RegSlotPxOUTT),
        others       => (others => '0')
    );
    hw_wdata_s <= (
        RegSlotPxOUT => pad(not PxOUT),
        others       => (others => '0')
    );

    -- Set and clear registers, joined with the tasks
    hw_set_s   <= (
        RegSlotPxOUT => woset_s(RegSlotPxOUTS) or task_set,
        others       => (others => '0')
    );
    hw_clr_s   <= (
        RegSlotPxOUT => w1c_s(RegSlotPxOUTC) or task_clr,
        others       => (others => '0')
    );

    -- Interrupt flag clears
    clr_if <= w1c_s(RegSlotPxIF)(num_pins - 1 downto 0);

end behavioral;
