-- VestaRV: I3C testbench
-- Tests transfers, address assignment, in-band interrupts and random faults
-- Ends in one deliberate failure, so a good run counts exactly one error

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.i3c_bfm_pkg.all;

entity I3C_tb is
    generic (
        -- Seed and length of the random groups
        STRESS_SEED  : positive := 1;
        STRESS_ITERS : natural  := 300
    );
end entity I3C_tb;

architecture sim of I3C_tb is

    -- === Constants ===
    -- Serial clock reference
    constant PERIOD : time := 40 ns;

    -- === Component declaration ===
    -- Declared here so that the bench compiles without the I3C source
    component I3C is
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            irq_tc      : out std_logic;
            irq_rxf     : out std_logic;
            irq_txe     : out std_logic;
            irq_nack    : out std_logic;
            irq_eod     : out std_logic;
            irq_arb     : out std_logic;
            irq_daa     : out std_logic;
            irq_ibi     : out std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);
            SDA_IN      : in  std_logic;
            SDA_OUT     : out std_logic;
            SDA_DIR     : out std_logic;
            SCL_IN      : in  std_logic;
            SCL_OUT     : out std_logic;
            SCL_DIR     : out std_logic
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Interrupts
    signal irq_tc   : std_logic;
    signal irq_rxf  : std_logic;
    signal irq_txe  : std_logic;
    signal irq_nack : std_logic;
    signal irq_eod  : std_logic;
    signal irq_arb  : std_logic;
    signal irq_daa  : std_logic;
    signal irq_ibi  : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- I3C pads
    signal dut_sda_out : std_logic;
    signal dut_sda_dir : std_logic;
    signal dut_scl_out : std_logic;
    signal dut_scl_dir : std_logic;

    -- Shared bus lines, weakly pulled high
    signal sda_bus : std_logic;
    signal scl_bus : std_logic;

    -- Target model drive and settings
    signal model_sda_out       : std_logic;
    signal model_sda_oe        : std_logic;
    signal model_scl_out       : std_logic;
    signal model_scl_oe        : std_logic;
    signal cfg_target_addr     : std_logic_vector(6 downto 0) := "1010000";
    signal cfg_legacy_mode     : boolean := false;
    signal cfg_num_read_bytes  : natural := 1;
    signal cfg_read_seed       : std_logic_vector(7 downto 0) := x"A5";
    signal cfg_corrupt_wparity : boolean := false;

    -- What the target model saw
    signal model_obs_addr       : std_logic_vector(6 downto 0);
    signal model_obs_rnw        : std_logic;
    signal model_obs_addr_acked : std_logic;
    signal model_obs_wdata      : i3c_byte_array(0 to I3C_MODEL_MAX_BYTES - 1);
    signal model_obs_wparity_ok : std_logic_vector(0 to I3C_MODEL_MAX_BYTES - 1);
    signal model_obs_wcount     : natural;
    signal model_obs_rcount     : natural;
    signal model_obs_txn_count  : natural;

    -- Address assignment on the first target, used by one group only
    signal cfg_daa_enable : boolean := false;

    -- Two more targets for ENTDAA: A has the lower PID and must win first
    signal a_sda_out       : std_logic;
    signal a_sda_oe        : std_logic;
    signal a_scl_out       : std_logic;
    signal a_scl_oe        : std_logic;
    signal b_sda_out       : std_logic;
    signal b_sda_oe        : std_logic;
    signal b_scl_out       : std_logic;
    signal b_scl_oe        : std_logic;
    signal a_daa_assigned  : std_logic;
    signal b_daa_assigned  : std_logic;
    signal m_daa_assigned  : std_logic;
    signal a_daa_dynaddr   : std_logic_vector(6 downto 0);
    signal b_daa_dynaddr   : std_logic_vector(6 downto 0);
    signal m_daa_dynaddr   : std_logic_vector(6 downto 0);
    signal a_daa_parity_ok : std_logic;
    signal b_daa_parity_ok : std_logic;
    signal a_enable        : boolean := false;
    signal b_enable        : boolean := false;
    -- Bytes that target A received at its new address
    signal a_obs_addr_acked : std_logic;
    signal a_obs_wdata      : i3c_byte_array(0 to I3C_MODEL_MAX_BYTES - 1);
    signal a_obs_wcount     : natural;

    -- Target A as the source of in-band interrupts (IBIs)
    signal a_ibi_trigger  : std_logic := '0';
    signal a_ibi_mdb      : std_logic_vector(7 downto 0) := (others => '0');
    signal a_ibi_has_data : boolean := true;
    signal a_obs_ibi_acked : std_logic;
    signal a_obs_ibi_count : natural;

    -- Monitor for short pulses on the internal serial clock
    signal cb_mon_en   : std_logic := '0';
    signal dut_baud    : std_logic;
    signal cb_pulses   : natural   := 0;
    signal cb_min_high : time      := 1 sec;

    -- Cycle count, fault injection and a timed IBI source for the random groups
    signal cyc : natural := 0;
    -- Make every target drop its frame, or its dynamic address
    signal model_abort : std_logic := '0';
    signal model_forget: std_logic := '0';
    signal cfg_pid     : std_logic_vector(47 downto 0) := (others => '0');
    signal b_pid       : std_logic_vector(47 downto 0) := x"B0000000000B";
    -- Any change restarts the count of SCL falls
    signal fault_arm : boolean := false;
    -- Hold SDA low after this SCL fall, for at most this long
    signal inj_bit : integer := -1;
    signal inj_len : time    := 0 ns;
    -- Silence the targets from this SCL fall on
    signal mute_from : integer   := -1;
    signal inj_low   : std_logic := '0';
    signal mute      : std_logic := '0';
    -- Any change starts one IBI attempt after this delay and phase
    signal ibi_arm   : boolean := false;
    signal ibi_delay : natural := 0;
    signal ibi_phase : time    := 0 ns;
    -- The attempt has not driven its START yet
    signal ibi_busy  : boolean   := false;
    signal ibi_trig2 : std_logic := '0';
    -- Bus lines with a released line read as 1
    signal sda_x : std_logic;
    signal scl_x : std_logic;
    -- High between START and STOP
    signal in_frame : boolean := false;
    signal ibi_trig : std_logic;
    -- Time and data byte of the last captured IBI
    signal ibi_cap     : time      := 0 ns;
    signal ibi_cap_mdb : std_logic_vector(7 downto 0) := x"00";
    signal dut_mdb     : std_logic_vector(7 downto 0);
    -- When the controller left idle and came back
    signal busy_rise : time := 0 ns;
    signal busy_fall : time := 0 ns;
    -- ClkMem period, or zero to use clk
    signal mem_per     : time      := 0 ns;
    signal clk_on      : boolean   := true;
    signal clk_mem_alt : std_logic := '0';

    -- Idle time after which a target may start an IBI
    constant T_AVAL : time := 1 us;

    -- Devices A and B, which raise IBIs on their own and repeat a refused one
    type nat2_t  is array (0 to 1) of natural;
    type time2_t is array (0 to 1) of time;
    type byte2_t is array (0 to 1) of std_logic_vector(7 downto 0);
    signal dev_on      : boolean := false;
    -- IBIs asked for, accepted and refused so far
    signal dev_req     : nat2_t  := (0, 0);
    signal dev_served  : nat2_t  := (0, 0);
    signal dev_refused : nat2_t  := (0, 0);
    -- Bus free time before a START
    signal dev_gap     : time2_t := (
        T_AVAL,
        T_AVAL
    );
    -- Data byte, which counts the accepted IBIs of the device
    signal dev_mdb     : byte2_t := (x"00", x"80");
    signal dev_trig    : std_logic_vector(0 to 1) := "00";
    signal dev_count   : nat2_t;
    signal dev_acked   : std_logic_vector(0 to 1);
    signal a_mdb       : std_logic_vector(7 downto 0);
    signal b_data      : boolean := true;
    -- SCL rises, and SDA edges with SCL high, in the last frame
    signal f_rises     : natural := 0;
    signal f_edges     : natural := 0;
    signal dut_ibip    : std_logic;
    signal ibip_fell   : time    := 0 ns;
    -- Device A has no table entry, so it is always refused
    signal dev_unlisted: boolean := false;
    signal tc_rose     : time    := 0 ns;
    -- Rises of the assignment interrupt, the time of the last one, and the SCL rises after it
    signal daa_count   : natural := 0;
    signal daa_rose    : time    := 0 ns;
    signal daa_left    : natural := 0;

    -- Check counter shared by all groups
    shared variable sb : scoreboard;

    -- True when no frame runs and both lines have been high for the gap
    impure function bus_free(gap : time) return boolean is
    begin
        return not (in_frame or sda_x = '0' or scl_x = '0' or sda_x'last_event < gap or scl_x'last_event < gap);
    end function;

begin

    -- Stops a run that hangs
    time_limit("I3C_TB", 250 ms + STRESS_ITERS * 500 us);

    -- === Bus monitors and fault injection ===
    -- Cycle count and normalized bus lines
    cyc <= cyc + 1 when rising_edge(clk);

    sda_x <= to_X01(sda_bus);
    scl_x <= to_X01(scl_bus);

    -- Pulls SDA low or silences the targets after a chosen SCL fall
    fault_proc : process (scl_x, fault_arm)
        variable n : natural := 0;
    begin
        if fault_arm'event then
            n := 0;
            inj_low <= '0';
            mute    <= '0';
        elsif scl_x'event and scl_x = '0' then
            inj_low <= '0';
            if n = inj_bit then
                inj_low <= '1', '0' after inj_len;
            end if;
            if mute_from >= 0 and n >= mute_from then
                mute <= '1';
            end if;
            n := n + 1;
        end if;
    end process fault_proc;

    -- Tracks whether a frame is running
    frame_proc : process (
        sda_x,
        scl_x,
        model_abort)
    begin
        if model_abort = '1' then
            in_frame <= false;
        elsif sda_x'event and scl_x = '1' then
            in_frame <= sda_x = '0';
        end if;
    end process frame_proc;

    ibi_trig <= a_ibi_trigger or ibi_trig2 or dev_trig(0);
    a_mdb    <= dev_mdb(0) when dev_on else a_ibi_mdb;

    -- Counts SCL rises and SDA edges in each frame
    frame_mon : process (sda_x, scl_x)
        variable rises : natural := 0;
        variable edges : natural := 0;
    begin
        if sda_x'event and scl_x = '1' and not scl_x'event then
            if not in_frame then
                rises := 0;
                edges := 0;
            end if;
            edges := edges + 1;
            if sda_x = '1' then
                f_rises <= rises;
                f_edges <= edges;
            end if;
        elsif scl_x'event and scl_x = '1' then
            rises := rises + 1;
        end if;
    end process frame_mon;

    -- Times when the IBI flag falls and the done interrupt rises
    dut_ibip  <= << signal dut.ibip_flag : std_logic >>;
    ibip_fell <= now when falling_edge(dut_ibip);
    tc_rose   <= now when rising_edge(irq_tc);

    -- Counts the assignment interrupts, and the bus clocks that follow each one
    daa_mon : process (irq_daa, scl_x)
    begin
        if rising_edge(irq_daa) then
            daa_count <= daa_count + 1;
            daa_rose  <= now;
            daa_left  <= 0;
        elsif rising_edge(scl_x) then
            daa_left <= daa_left + 1;
        end if;
    end process daa_mon;

    dev_count(0) <= a_obs_ibi_count;
    dev_acked(0) <= a_obs_ibi_acked;

    -- Two devices that raise IBIs on their own and check each frame
    dev_gen : for i in 0 to 1 generate
        dev_agent : process
            variable n    : natural;
            variable want : natural;
            variable t0   : time;

            procedure dchk(
                cond : boolean;
                msg  : string) is
            begin
                sb.check(
                    cond,
                    "GROUP28 seed " & integer'image(STRESS_SEED) & " device " & integer'image(i) & ": " & msg);
            end procedure;
        begin
            if dev_served(i) = dev_req(i) then
                wait until dev_served(i) /= dev_req(i);
            end if;
            while not bus_free(dev_gap(i)) loop
                wait for 10 ns;
            end loop;
            n  := dev_count(i);
            t0 := now;
            dev_trig(i) <= '1';
            wait for 1 ns;
            dev_trig(i) <= '0';
            if in_frame then
                wait until not in_frame;
            end if;
            wait for 1 ns;
            -- Same count: the header lost to a lower address
            if dev_count(i) /= n then
                want := 10;
                if dev_acked(i) = '1' then
                    if i = 0 or b_data then
                        want := 19;
                    end if;
                    dev_served(i) <= dev_served(i) + 1;
                    dev_mdb(i)    <= std_logic_vector(unsigned(dev_mdb(i)) + 1);
                else
                    dev_refused(i) <= dev_refused(i) + 1;
                    dchk(
                        dut_ibip = '1' or ibip_fell > t0 or (i = 0 and dev_unlisted),
                        "refused although I3CIBIP is clear");
                end if;
                dchk(
                    f_rises = want,
                    "the IBI frame has " & integer'image(f_rises) & " SCL cycles, not " & integer'image(want));
                dchk(f_edges = 2, "SDA moves with SCL high only at START and STOP");
                wait for 0 ns;
            end if;
        end process dev_agent;
    end generate dev_gen;

    -- Raises one IBI after a chosen delay once the bus is free
    ibi_agent : process
        variable t0 : time;
    begin
        wait on ibi_arm;
        ibi_busy <= true;
        for i in 1 to ibi_delay loop
            wait until clk = '1';
        end loop;
        wait for ibi_phase;
        while not bus_free(T_AVAL) loop
            wait for 10 ns;
        end loop;
        ibi_trig2 <= '1';
        wait for 1 ns;
        ibi_trig2 <= '0';
        ibi_busy  <= false;
    end process ibi_agent;

    -- Shortest high pulse of the serial clock; a whole one is half a clock period
    dut_baud <= << signal dut.clk_baud : std_logic >>;
    cb_mon : process
        variable t_rise : time := 0 ns;
    begin
        wait on dut_baud;
        if dut_baud = '1' then
            t_rise := now;
        elsif cb_mon_en = '1' and t_rise > 0 ns then
            cb_pulses <= cb_pulses + 1;
            if (now - t_rise) < cb_min_high then
                cb_min_high <= now - t_rise;
            end if;
        end if;
    end process cb_mon;

    -- === Clocks and event times ===
    -- Clock
    clk    <= not clk after PERIOD / 2 when clk = '1' or clk_on;
    -- Register-bus clock, which never stops, as on the chip
    ClkMem  <= clk when mem_per = 0 ns else clk_mem_alt;
    alt_clk : process
    begin
        wait until mem_per /= 0 ns;
        while mem_per /= 0 ns loop
            clk_mem_alt <= not clk_mem_alt;
            wait for mem_per / 2;
        end loop;
        clk_mem_alt <= '0';
    end process alt_clk;

    -- Time and data byte of the last captured IBI
    dut_mdb <= << signal dut.ibi_mdb : std_logic_vector(7 downto 0) >>;
    ibi_mon : process
    begin
        wait on dut_mdb;
        if dut_mdb /= x"00" then
            ibi_cap     <= now;
            ibi_cap_mdb <= dut_mdb;
        end if;
    end process ibi_mon;

    -- Times when the controller goes busy and idle
    busy_mon : process
    begin
        wait until << signal dut.busy : std_logic >> = '1';
        busy_rise <= now;
        wait until << signal dut.busy : std_logic >> = '0';
        busy_fall <= now;
    end process busy_mon;

    -- === Open-drain bus ===
    -- Any low wins, a released line is high, and an injected low beats every driver
    sda_bus <= dut_sda_out   when dut_sda_dir  = '1' and inj_low = '0' else 'Z';
    sda_bus <= model_sda_out when model_sda_oe = '1' and inj_low = '0' and mute = '0' else 'Z';
    sda_bus <= a_sda_out     when a_sda_oe     = '1' and inj_low = '0' and mute = '0' else 'Z';
    sda_bus <= b_sda_out     when b_sda_oe     = '1' and inj_low = '0' and mute = '0' else 'Z';
    sda_bus <= '0'           when inj_low = '1' else 'Z';
    sda_bus <= 'H';

    scl_bus <= dut_scl_out   when dut_scl_dir  = '1' else 'Z';
    scl_bus <= model_scl_out when model_scl_oe = '1' else 'Z';
    scl_bus <= a_scl_out     when a_scl_oe     = '1' else 'Z';
    scl_bus <= b_scl_out     when b_scl_oe     = '1' else 'Z';
    scl_bus <= 'H';

    -- === Device under test ===
    -- I3C controller
    dut : component I3C
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_tc      => irq_tc,
            irq_rxf     => irq_rxf,
            irq_txe     => irq_txe,
            irq_nack    => irq_nack,
            irq_eod     => irq_eod,
            irq_arb     => irq_arb,
            irq_daa     => irq_daa,
            irq_ibi     => irq_ibi,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            SDA_IN      => sda_bus,
            SDA_OUT     => dut_sda_out,
            SDA_DIR     => dut_sda_dir,
            SCL_IN      => scl_bus,
            SCL_OUT     => dut_scl_out,
            SCL_DIR     => dut_scl_dir
        );

    -- === Target models ===
    -- First target
    target : entity work.I3C_target_model
        port map (
            scl                 => scl_bus,
            sda_in              => sda_bus,
            sda_out             => model_sda_out,
            sda_oe              => model_sda_oe,
            scl_out             => model_scl_out,
            scl_oe              => model_scl_oe,
            cfg_target_addr     => cfg_target_addr,
            cfg_legacy_mode     => cfg_legacy_mode,
            cfg_num_read_bytes  => cfg_num_read_bytes,
            cfg_read_seed       => cfg_read_seed,
            cfg_corrupt_wparity => cfg_corrupt_wparity,
            cfg_daa_enable      => cfg_daa_enable,
            cfg_pid             => cfg_pid,
            cfg_abort           => model_abort,
            cfg_forget          => model_forget,
            obs_addr            => model_obs_addr,
            obs_rnw             => model_obs_rnw,
            obs_addr_acked      => model_obs_addr_acked,
            obs_wdata           => model_obs_wdata,
            obs_wparity_ok      => model_obs_wparity_ok,
            obs_wcount          => model_obs_wcount,
            obs_rcount          => model_obs_rcount,
            obs_txn_count       => model_obs_txn_count,
            obs_daa_assigned    => m_daa_assigned,
            obs_daa_dynaddr     => m_daa_dynaddr,
            obs_daa_parity_ok   => open
        );

    -- Two targets for address assignment
    daa_a : entity work.I3C_target_model
        port map (
            scl               => scl_bus,
            sda_in            => sda_bus,
            sda_out           => a_sda_out,
            sda_oe            => a_sda_oe,
            scl_out           => a_scl_out,
            scl_oe            => a_scl_oe,
            cfg_target_addr   => "1000000",
            cfg_daa_enable    => a_enable,
            cfg_pid           => x"A0000000000A",
            cfg_bcr           => x"11",
            cfg_dcr           => x"22",
            cfg_abort         => model_abort,
            cfg_forget        => model_forget,
            cfg_ibi_trigger   => ibi_trig,
            cfg_ibi_mdb       => a_mdb,
            cfg_ibi_has_data  => a_ibi_has_data,
            obs_addr_acked    => a_obs_addr_acked,
            obs_wdata         => a_obs_wdata,
            obs_wcount        => a_obs_wcount,
            obs_daa_assigned  => a_daa_assigned,
            obs_daa_dynaddr   => a_daa_dynaddr,
            obs_daa_parity_ok => a_daa_parity_ok,
            obs_ibi_acked     => a_obs_ibi_acked,
            obs_ibi_count     => a_obs_ibi_count
        );

    daa_b : entity work.I3C_target_model
        port map (
            scl               => scl_bus,
            sda_in            => sda_bus,
            sda_out           => b_sda_out,
            sda_oe            => b_sda_oe,
            scl_out           => b_scl_out,
            scl_oe            => b_scl_oe,
            cfg_target_addr   => "1000001",
            cfg_daa_enable    => b_enable,
            cfg_abort         => model_abort,
            cfg_forget        => model_forget,
            cfg_pid           => b_pid,
            cfg_bcr           => x"33",
            cfg_dcr           => x"44",
            cfg_ibi_trigger   => dev_trig(1),
            cfg_ibi_mdb       => dev_mdb(1),
            cfg_ibi_has_data  => b_data,
            obs_ibi_acked     => dev_acked(1),
            obs_ibi_count     => dev_count(1),
            obs_daa_assigned  => b_daa_assigned,
            obs_daa_dynaddr   => b_daa_dynaddr,
            obs_daa_parity_ok => b_daa_parity_ok
        );

    -- === Tests ===
    -- Main test
    stim_proc : process
        -- Captured data byte, kept for the negative control
        variable neg_ibi_mdb : std_logic_vector(7 downto 0) := (others => '0');

        -- === Directed groups: helpers ===
        -- Sets up the first target for the next frame
        procedure set_target(
            addr    : std_logic_vector(6 downto 0) := "1010000";
            legacy  : boolean := false;
            nread   : natural := 1;
            seed    : std_logic_vector(7 downto 0) := x"A5";
            corrupt : boolean := false) is
        begin
            cfg_target_addr     <= addr;
            cfg_legacy_mode     <= legacy;
            cfg_num_read_bytes  <= nread;
            cfg_read_seed       <= seed;
            cfg_corrupt_wparity <= corrupt;
            -- Let the settings settle first
            wait for 1 ns;
        end procedure;

        -- Launches a transaction by writing CR and CMD
        procedure start(
            addr    : std_logic_vector(6 downto 0) := "1010000";
            rnw     : std_logic := '0';
            busmode : std_logic := '0';
            dlen    : natural := 1;
            odbr    : std_logic_vector(7 downto 0) := x"04";
            ppbr    : std_logic_vector(7 downto 0) := x"01";
            tcie    : std_logic := '0';
            errie   : std_logic := '0';
            rxfie   : std_logic := '0';
            txeie   : std_logic := '0') is
        begin
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(
                busmode => busmode,
                tcie    => tcie,
                errie   => errie,
                rxfie   => rxfie,
                txeie   => txeie,
                odbr    => odbr,
                ppbr    => ppbr));
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd(
                addr,
                rnw,
                dlen => std_logic_vector(to_unsigned(dlen, 8))));
        end procedure;

        -- Clears SR bits; the extra read ends the clear pulse before SR is read again
        procedure clear_flags(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, SlotI3CxSR, mask);
            bus_read(clk, pbus, rdata_out, SlotI3CxCR, r);
        end procedure;

        -- Reads one register and checks it
        procedure expect_reg(
            tag  : string;
            slot : natural;
            exp  : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, rdata_out, slot, r);
            sb.check_slv(tag, r, exp);
        end procedure;

        -- Reads SR and checks one bit
        procedure expect_sr_bit(
            tag    : string;
            sr_bit : natural;
            exp    : std_logic) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, rdata_out, SlotI3CxSR, r);
            sb.check_bit(tag, r(sr_bit), exp);
        end procedure;

        -- Waits for one SR bit and checks that it comes in time
        procedure expect_flag(
            tag    : string;
            sr_bit : natural;
            value  : std_logic := '1') is
            variable ok : boolean;
        begin
            i3c_wait_sr_bit(clk, pbus, rdata_out, sr_bit, value, ok);
            sb.check_true(tag, ok);
        end procedure;

        -- Waits for the end of the transaction
        procedure expect_idle(tag : string) is
        begin
            expect_flag(tag, SrBitBUSY, '0');
        end procedure;

        -- Sends the next byte of a write when the controller asks for it
        procedure feed_byte(data : std_logic_vector(7 downto 0)) is
        begin
            bus_write(clk, pbus, SlotI3CxTX, x"000000" & data);
            clear_flags(sr_mask(SrBitTXEIF));
        end procedure;

        -- === Random groups: helpers ===
        -- Random numbers, and the case number that a failure prints
        variable rand  : random_gen;
        variable rcase : natural := 0;

        -- Bit-rate dividers to sweep
        type nat_arr is array (natural range <>) of natural;
        constant DIVS_A : nat_arr := (0, 1, 3, 10, 30, 100, 255);
        constant DIVS_B : nat_arr := (0, 5, 12, 40, 120, 255);
        constant DIVS_C : nat_arr := (0, 1, 5, 2, 13, 30);

        -- DCR, BCR and PID of targets A and B; bit 2 of the BCR says that IBIs carry a data byte
        constant INFO_A : std_logic_vector(31 downto 0) := x"2204A000";
        constant INFO_B : std_logic_vector(31 downto 0) := x"4404B000";

        -- Bytes to write, and bytes that serve read
        variable tx_b : i3c_byte_array(0 to 15);
        variable rx_b : i3c_byte_array(0 to 15);
        variable rx_n : natural;
        -- Every SR bit seen set during the transaction
        variable flags   : std_logic_vector(31 downto 0);
        variable ended   : boolean;
        variable stopped : boolean;
        -- Cycle of the launch
        variable c0 : natural;
        -- Longest time from a launch to its end
        variable worst : time := 0 ns;

        -- Random byte
        impure function rbyte return std_logic_vector is
        begin
            return std_logic_vector(to_unsigned(rand.int(0, 255), 8));
        end function;

        -- Check that prints only a failure, with the seed and the case
        procedure check(
            cond : boolean;
            msg  : string) is
        begin
            sb.check(cond, "STRESS seed " & integer'image(STRESS_SEED) & " case " & integer'image(rcase) & ": " & msg);
        end procedure;

        -- One access that must not disturb the running transaction
        procedure make_noise(t : i3c_txn_t) is
            variable d    : std_logic_vector(31 downto 0);
            variable junk : i3c_txn_t := t;
        begin
            case rand.int(0, 4) is
                when 0 => bus_read(clk, pbus, rdata_out, SlotI3CxRX, d);
                when 1 => bus_read(clk, pbus, rdata_out, SlotI3CxIBI, d);
                when 2 => bus_read(clk, pbus, rdata_out, SlotI3CxDAT, d);
                when 3 => bus_read(clk, pbus, rdata_out, SlotI3CxCMD, d);
                when others =>
                    -- It keeps the settings it was launched with
                    junk.od     := rand.int(0, 20);
                    junk.pp     := rand.int(0, 20);
                    junk.legacy := not t.legacy;
                    bus_write(clk, pbus, SlotI3CxCR, cr_of(junk));
            end case;
        end procedure;

        -- Plain software: polls SR, answers each flag and stops when BUSY falls
        procedure serve(t : i3c_txn_t) is
            variable d     : std_logic_vector(31 downto 0);
            variable tx_n  : natural := 1;
            variable last  : boolean := false;
            variable limit : natural;
        begin
            rx_n    := 0;
            flags   := (others => '0');
            ended   := false;
            stopped := false;
            limit   := cyc + 3000 + slow(t) * (400 + 60 * t.n) + t.gap * 8 * (t.n + 1);
            if t.daarun = '1' then
                limit := limit + slow(t) * 2000;
            end if;
            loop
                if t.stop_at >= 0 and cyc >= c0 + t.stop_at - 3 then
                    while cyc < c0 + t.stop_at loop
                        wait_falling(clk, 1);
                    end loop;
                    bus_write(clk, pbus, SlotI3CxCR, cr_of(t, '0'));
                    bus_read(clk, pbus, rdata_out, SlotI3CxCR, d);
                    check(dut_sda_dir = '0' and scl_x = '1', "a cleared I3CEN releases the bus");
                    stopped := true;
                    return;
                end if;
                bus_read(clk, pbus, rdata_out, SlotI3CxSR, d);
                check(not is_x(d), "I3CxSR has no X");
                flags := flags or d;
                if d(SrBitRXFULL) = '1' then
                    wait_falling(clk, rand.int(0, t.gap));
                    bus_read(clk, pbus, rdata_out, SlotI3CxRX, d);
                    rx_b(rx_n mod 16) := d(7 downto 0);
                    rx_n := rx_n + 1;
                    bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitRXFULL));
                elsif d(SrBitTXEIF) = '1' then
                    bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitTXEIF));
                    if tx_n < t.n then
                        wait_falling(clk, rand.int(0, t.gap));
                        bus_write(clk, pbus, SlotI3CxTX, x"000000" & tx_b(tx_n mod 16));
                    end if;
                    tx_n := tx_n + 1;
                elsif d(SrBitBUSY) = '0' then
                    ended := last;
                    exit when last;
                    last := true;
                elsif t.noise and rand.int(0, 3) = 0 then
                    make_noise(t);
                end if;
                exit when cyc > limit;
            end loop;
            check(ended, "the transaction ends");
        end procedure;

        -- Set up and launch one transaction
        procedure launch(
            t  : i3c_txn_t;
            sr : std_logic := '0') is
            variable d : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, SlotI3CxCR, cr_of(t));
            if t.rnw = '0' and t.n > 0 then
                bus_write(clk, pbus, SlotI3CxTX, x"000000" & tx_b(0));
            end if;
            bus_write(clk, pbus, SlotI3CxCMD, cmd_of(t, sr));
            c0 := cyc;
            if t.stop_at < 0 or t.stop_at > 6 then
                bus_read(clk, pbus, rdata_out, SlotI3CxSR, d);
                check(d(SrBitBUSY) = '1', "BUSY reads 1 right after the launch");
            end if;
        end procedure;

        -- Launches one transaction and serves it to its end
        procedure run_txn(
            t  : i3c_txn_t;
            sr : std_logic := '0') is
        begin
            launch(t, sr);
            serve(t);
        end procedure;

        -- A finished transaction reports one end, and an address assignment also its own flag
        procedure check_one_end(t : i3c_txn_t) is
        begin
            check(flags(SrBitTCIF) = '1', "I3CTCIF after every transaction");
            check(flags(SrBitDAADONE) = (t.daarun or t.dasa), "I3CDAADONE after every address assignment only");
        end procedure;

        -- Clears every flag, then checks that nothing moves on its own
        procedure quiet(t : i3c_txn_t) is
            variable d : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, SlotI3CxSR, SR_ALL_FLAGS);
            wait_falling(clk, 20 + 8 * slow(t));
            bus_read(clk, pbus, rdata_out, SlotI3CxSR, d);
            check(d = x"00000000", "an idle controller stays idle, I3CxSR = " & hex(d));
            check(sda_x = '1' and scl_x = '1', "an idle bus is high");
        end procedure;

        -- Waits for one flag and reports one that never comes
        procedure await_flag(
            b    : natural;
            name : string) is
            variable d : std_logic_vector(31 downto 0);
        begin
            for i in 1 to 8000 loop
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, d);
                exit when d(b) = '1';
            end loop;
            check(d(b) = '1', name & " comes");
        end procedure;

        -- Waits until the controller is idle; d is the last value of SR
        procedure await_idle(d : out std_logic_vector(31 downto 0)) is
        begin
            loop
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, d);
                exit when d(SrBitBUSY) = '0';
            end loop;
        end procedure;

        -- Makes every target drop its frame and clear the injected faults
        procedure release_targets is
        begin
            model_abort <= '1';
            wait_falling(clk, 2);
            model_abort <= '0';
            inj_bit     <= -1;
            mute_from   <= -1;
            fault_arm   <= not fault_arm;
            wait_falling(clk, 2);
        end procedure;

        -- Makes every target also drop its dynamic address
        procedure forget_targets is
        begin
            model_forget <= '1';
            release_targets;
            model_forget <= '0';
        end procedure;

        -- A plain write and a plain read must work, whatever happened before
        procedure recover is
            variable t : i3c_txn_t := TXN0;
        begin
            release_targets;
            set_target(t.addr, nread => 2, seed => rbyte);
            if not ended then
                bus_write(clk, pbus, SlotI3CxCR, x"00000000");
            end if;
            t.od := rand.int(0, 2);
            t.pp := rand.int(0, 2);
            bus_write(clk, pbus, SlotI3CxCR, cr_of(t));
            quiet(t);
            t.n     := 2;
            tx_b(0) := rbyte;
            tx_b(1) := rbyte;
            run_txn(t);
            check(
                flags(SrBitTCIF) = '1' and flags(SrBitANACK) = '0' and model_obs_wcount = 2
                    and model_obs_wdata(0) = tx_b(0) and model_obs_wdata(1) = tx_b(1),
                "recovery write");
            quiet(t);
            t.rnw := '1';
            run_txn(t);
            check(
                flags(SrBitTCIF) = '1' and flags(SrBitANACK) = '0' and rx_n = 2
                    and rx_b(0) = i3c_read_pattern(t.addr, cfg_read_seed, 0)
                    and rx_b(1) = i3c_read_pattern(t.addr, cfg_read_seed, 1),
                "recovery read");
            quiet(t);
        end procedure;

        -- Asks target A for one IBI after a delay
        procedure ask_ibi(
            delay : natural;
            phase : time;
            mdb   : std_logic_vector(7 downto 0)) is
        begin
            a_ibi_mdb <= mdb;
            ibi_delay <= delay;
            ibi_phase <= phase;
            wait for 0 ns;
            ibi_arm   <= not ibi_arm;
            wait_falling(clk, 1);
        end procedure;

        -- Each IBI is served once and whole; one that lost its header is raised again
        procedure finish_ibi(
            t      : i3c_txn_t;
            before : natural;
            mdb    : std_logic_vector(7 downto 0)) is
            variable d     : std_logic_vector(31 downto 0);
            variable tries : natural := 0;
            variable limit : natural;
        begin
            loop
                limit := cyc + 2000 + 200 * slow(t);
                loop
                    wait_falling(clk, 4);
                    exit when (not ibi_busy and a_obs_ibi_count /= before) or cyc > limit;
                    -- Lost: no START pending, no frame and the bus idle again
                    exit when not ibi_busy and sda_x = '1' and scl_x = '1'
                              and sda_x'last_event > 40 * slow(t) * PERIOD and scl_x'last_event > 40 * slow(t) * PERIOD;
                end loop;
                exit when a_obs_ibi_count /= before or tries = 2 or cyc > limit;
                bus_read(clk, pbus, rdata_out, SlotI3CxSR, d);
                check(d(SrBitIBIP) = '0', "an IBI that lost its header is not reported");
                tries := tries + 1;
                ask_ibi(0, 0 ns, mdb);
            end loop;
            wait_falling(clk, 6 * slow(t) + 10);
            bus_read(clk, pbus, rdata_out, SlotI3CxSR, d);
            check(d(SrBitBUSY) = '0', "the controller is idle after the IBI");
            check(
                a_obs_ibi_count = before + 1,
                "one IBI frame per IBI, saw " & integer'image(a_obs_ibi_count - before));
            check(a_obs_ibi_acked = t.ibien, "I3CIBIEN decides the ACK");
            check(d(SrBitIBIP) = t.ibien, "I3CIBIP follows the ACK");
            bus_read(clk, pbus, rdata_out, SlotI3CxIBI, d);
            if t.ibien = '1' then
                check(d = i3c_ibi_word(a_daa_dynaddr, mdb), "the IBI snapshot, got " & hex(d));
            else
                check(d = x"00000000", "a NACKed IBI leaves no snapshot");
            end if;
        end procedure;

        -- Puts target A alone on the bus, listed with a data byte in entry 0
        procedure assign_a is
        begin
            a_enable       <= true;
            b_enable       <= false;
            cfg_daa_enable <= false;
            forget_targets;
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0001000"));
            for i in 1 to 3 loop
                bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(i, '1'));
            end loop;
            run_txn(entdaa_txn);
            check(a_daa_assigned = '1' and a_daa_dynaddr = "0001000", "model A takes 0x08");
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '1', "0001000", '1'));
            bus_write(clk, pbus, SlotI3CxDATINFO, INFO_A);
            quiet(TXN0);
        end procedure;

        -- Checks an undisturbed private transfer from both ends
        procedure grade(
            t     : i3c_txn_t;
            nread : natural;
            hit   : boolean) is
            variable want : natural;
            variable skip : natural;
            variable good : boolean;
        begin
            check(flags(SrBitTCIF) = '1', "I3CTCIF set");
            check(flags(SrBitARBLOST) = '0', "no arbitration loss");
            check(flags(SrBitDAADONE) = '0', "I3CDAADONE only after an address assignment");
            check((flags(SrBitANACK) = '0') = hit, "I3CANACK only without a target");
            if t.rnw = '1' then
                want := t.n;
                if t.legacy = '0' and nread < t.n then
                    want := nread;
                end if;
                if not hit then
                    want := 0;
                end if;
                check((flags(SrBitEODF) = '1') = (want < t.n and hit), "I3CEODF only on a short read");
                check(rx_n = want, "bytes read: " & integer'image(rx_n) & " want " & integer'image(want));
                good := true;
                for i in 0 to want - 1 loop
                    good := good and rx_b(i) = i3c_read_pattern(t.addr, cfg_read_seed, i);
                end loop;
                check(good, "read data");
            elsif hit and t.stop = '1' then
                skip := 0;
                if t.ccc = '1' and t.cccdir = '0' then
                    skip := 1;
                    check(model_obs_wdata(0) = t.op, "CCC opcode");
                end if;
                check(
                    model_obs_wcount = t.n + skip,
                    "bytes written: " & integer'image(model_obs_wcount) & " want " & integer'image(t.n + skip));
                good := true;
                for i in 0 to t.n - 1 loop
                    good := good and model_obs_wdata(i + skip) = tx_b(i) and model_obs_wparity_ok(i + skip) = '1';
                end loop;
                check(good, "written data and parity");
            end if;
        end procedure;

        -- Runs a transaction beside an IBI; both must be served, in either order
        procedure run_beside_ibi(
            t      : i3c_txn_t;
            before : natural;
            nread  : natural;
            hit    : boolean;
            mdb    : std_logic_vector(7 downto 0)) is
            variable d : std_logic_vector(31 downto 0);
        begin
            run_txn(t);
            if flags(SrBitTCIF) = '0' then
                check(a_obs_ibi_count = before + 1, "a launch is refused only for an IBI");
                run_txn(t);
            end if;
            if flags(SrBitARBLOST) = '0' then
                grade(t, nread, hit);
            else
                check(t.ccc = '1' or t.addr > "0001000", "only a header above the target's address can lose");
                if a_obs_ibi_count = before then
                    bus_read(clk, pbus, rdata_out, SlotI3CxIBI, d);
                    check(d = x"00000000", "a lost header is not served as an IBI, got " & hex(d));
                end if;
                release_targets;
            end if;
            finish_ibi(t, before, mdb);
        end procedure;

        -- === Directed groups ===
        -- Group 0: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP 0: reset defaults ===";
            expect_reg("GROUP0: SR resets to 0", SlotI3CxSR, x"00000000");
            expect_reg("GROUP0: RX resets to 0", SlotI3CxRX, x"00000000");
            expect_reg("GROUP0: CR resets to 0 except SDAPP=1", SlotI3CxCR, x"00000004");
            expect_reg("GROUP0: CMD resets to 0", SlotI3CxCMD, x"00000000");
            expect_reg("GROUP0: TX resets to 0", SlotI3CxTX, x"00000000");
            expect_reg("GROUP0: slot 9, outside the nine-word window, reads 0", 9, x"00000000");
        end procedure;

        -- Group 0b: register storage and byte lanes; I3CEN is 0, so CMD starts nothing
        procedure test_registers is
        begin
            report "=== GROUP 0b: register file ===";
            -- Reserved bits read 0
            bus_write(clk, pbus, SlotI3CxCR, x"000000F0");
            expect_reg("GROUP0b: CR[7:4] is reserved and reads 0", SlotI3CxCR, x"00000000");
            bus_write(clk, pbus, SlotI3CxCMD, x"0000C000");
            expect_reg("GROUP0b: CMD[15:14] is reserved and reads 0", SlotI3CxCMD, x"00000000");

            bus_write(clk, pbus, SlotI3CxCMD, x"7FFF3FFF");
            expect_reg("GROUP0b: CMD holds every field bit written", SlotI3CxCMD, x"7FFF3FFF");
            bus_write(clk, pbus, SlotI3CxCMD, x"00000000");
            bus_write_lanes(clk, pbus, SlotI3CxCMD, "1011", x"00FF0000");
            expect_reg("GROUP0b: CMD lane 2 alone moves bits 23:16", SlotI3CxCMD, x"00FF0000");
            bus_write(clk, pbus, SlotI3CxCMD, x"00000000");
            expect_reg("GROUP0b: CMD back to 0", SlotI3CxCMD, x"00000000");

            bus_write(clk, pbus, SlotI3CxTX, x"7FFFFFA5");
            expect_reg("GROUP0b: TX implements bits 7:0 only", SlotI3CxTX, x"000000A5");
            bus_write(clk, pbus, SlotI3CxTX, x"00000000");

            bus_write(clk, pbus, SlotI3CxRX, x"7FFFFFFF");
            expect_reg("GROUP0b: RX is read-only", SlotI3CxRX, x"00000000");

            -- Every field but I3CEN
            bus_write(clk, pbus, SlotI3CxCR, x"3FFFFF0E");
            expect_reg("GROUP0b: CR holds every field bit written", SlotI3CxCR, x"3FFFFF0E");
            bus_write(clk, pbus, SlotI3CxCR, x"00000000");
            bus_write_lanes(clk, pbus, SlotI3CxCR, "0111", x"7F000000");
            expect_reg("GROUP0b: CR lane 3 alone moves bits 29:24", SlotI3CxCR, x"3F000000");
            -- Back to the reset value
            bus_write(clk, pbus, SlotI3CxCR, x"00000004");
            expect_reg("GROUP0b: CR back to its reset value", SlotI3CxCR, x"00000004");

            -- An index outside the device table stores nothing and reads only the index
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(5, '1', "1111111", '1', "1111111", '1'));
            expect_reg("GROUP0b: DAT at IDX 5 reads the index alone", SlotI3CxDAT, x"00000005");
            expect_reg("GROUP0b: DATPID at IDX 5 reads 0", SlotI3CxDATPID, x"00000000");
            expect_reg("GROUP0b: DATINFO at IDX 5 reads 0", SlotI3CxDATINFO, x"00000000");
            -- Select entry 0 again
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0'));
        end procedure;

        -- Group 1: write of one byte
        procedure test_write is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 1: SDR write ===";
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"0000003C");
            start(tcie => '1', errie => '1', txeie => '1');

            expect_idle("GROUP1: BUSY cleared within bound");
            sb.check_bit("GROUP1: address ACKed", model_obs_addr_acked, '1');
            sb.check_slv("GROUP1: model saw addr 0x50", model_obs_addr, "1010000");
            sb.check_bit("GROUP1: model saw RNW=0 (write)", model_obs_rnw, '0');
            sb.check_true("GROUP1: model captured exactly 1 byte", model_obs_wcount = 1);
            sb.check_slv("GROUP1: model captured TX byte 0x3C", model_obs_wdata(0), x"3C");
            sb.check_bit("GROUP1: model's own parity check passed", model_obs_wparity_ok(0), '1');

            bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
            sb.check_bit("GROUP1: TCIF set", rdw(SrBitTCIF), '1');
            sb.check_bit("GROUP1: ANACK NOT set", rdw(SrBitANACK), '0');
            clear_flags(x"0000000E");
            expect_sr_bit("GROUP1: TCIF cleared", SrBitTCIF, '0');
        end procedure;

        -- Group 2: read of one byte
        procedure test_read is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 2: SDR read ===";
            set_target;
            start(rnw => '1', tcie => '1', errie => '1', rxfie => '1');

            expect_idle("GROUP2: BUSY cleared within bound");

            bus_read(clk, pbus, rdata_out, SlotI3CxRX, rdw);
            -- Literal expected byte, independent of the pattern the model uses
            sb.check_slv("GROUP2: RX matches HAND-COMPUTED literal 0xF5", rdw(7 downto 0), x"F5");
            sb.check_slv(
                "GROUP2: RX matches i3c_read_pattern()",
                rdw(7 downto 0),
                i3c_read_pattern("1010000", x"A5", 0));

            bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
            sb.check_bit("GROUP2: RXFULL set", rdw(SrBitRXFULL), '1');
            sb.check_bit("GROUP2: TCIF set", rdw(SrBitTCIF), '1');
            sb.check_bit("GROUP2: EODF NOT set", rdw(SrBitEODF), '0');
            clear_flags(x"0000000E");
        end procedure;

        -- Group 3: transfers of several bytes
        procedure test_multi_byte is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 3: multi-byte streaming ===";
            -- Write of three bytes
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"00000011");
            start(dlen => 3, tcie => '1', errie => '1', txeie => '1');

            expect_flag("GROUP3a: TXEIF set for byte 1", SrBitTXEIF);
            feed_byte(x"22");

            expect_flag("GROUP3a: TXEIF set for byte 2", SrBitTXEIF);
            feed_byte(x"33");

            expect_idle("GROUP3a: BUSY cleared within bound");
            sb.check_true("GROUP3a: model captured exactly 3 bytes", model_obs_wcount = 3);
            sb.check_slv("GROUP3a: byte0 = 0x11", model_obs_wdata(0), x"11");
            sb.check_slv("GROUP3a: byte1 = 0x22", model_obs_wdata(1), x"22");
            sb.check_slv("GROUP3a: byte2 = 0x33", model_obs_wdata(2), x"33");
            sb.check_bit(
                "GROUP3a: all 3 parity checks passed",
                (model_obs_wparity_ok(0) and model_obs_wparity_ok(1) and model_obs_wparity_ok(2)),
                '1');
            clear_flags(x"0000000E");

            -- Read of three bytes, exactly as many as the target has
            set_target(nread => 3, seed => x"5A");
            start(rnw => '1', dlen => 3, tcie => '1', errie => '1', rxfie => '1');

            for i in 0 to 2 loop
                expect_flag("GROUP3b: RXFULL set for byte " & integer'image(i), SrBitRXFULL);
                bus_read(clk, pbus, rdata_out, SlotI3CxRX, rdw);
                sb.check_slv(
                    "GROUP3b: RX byte " & integer'image(i) & " matches pattern",
                    rdw(7 downto 0),
                    i3c_read_pattern("1010000", x"5A", i));
                clear_flags(sr_mask(SrBitRXFULL));
            end loop;

            expect_idle("GROUP3b: BUSY cleared within bound");
            bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
            sb.check_bit("GROUP3b: TCIF set", rdw(SrBitTCIF), '1');
            sb.check_bit("GROUP3b: EODF NOT set", rdw(SrBitEODF), '0');
            clear_flags(x"0000000E");
        end procedure;

        -- Group 4: a read that the target ends early
        procedure test_short_read is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 4: read early-terminate (EODF) ===";
            -- The target has one byte and the controller asks for more
            set_target(seed => x"5A");
            start(rnw => '1', dlen => 3, tcie => '1', errie => '1', rxfie => '1');

            expect_flag("GROUP4: RXFULL set for the target's 1 available byte", SrBitRXFULL);
            bus_read(clk, pbus, rdata_out, SlotI3CxRX, rdw);
            sb.check_slv("GROUP4: RX byte0 matches pattern", rdw(7 downto 0), i3c_read_pattern("1010000", x"5A", 0));
            clear_flags(sr_mask(SrBitRXFULL));

            expect_idle("GROUP4: BUSY cleared within bound (short read)");
            expect_sr_bit("GROUP4: EODF set (short read)", SrBitEODF, '1');
            clear_flags(x"0000000E");
        end procedure;

        -- Group 5: address not acknowledged
        procedure test_nack is
        begin
            report "=== GROUP 5: address NACK ===";
            -- The command goes to another address than the target has
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"00000099");
            start("1010001", tcie => '1', errie => '1');

            expect_idle("GROUP5: BUSY cleared within bound");
            sb.check_bit("GROUP5: model did NOT ack the mismatched address", model_obs_addr_acked, '0');
            expect_sr_bit("GROUP5: ANACK set", SrBitANACK, '1');
            clear_flags(x"0000001E");
        end procedure;

        -- Group 6: legacy I2C transfer
        procedure test_legacy is
        begin
            report "=== GROUP 6: legacy-I2C transfer ===";
            set_target(legacy => true);
            bus_write(clk, pbus, SlotI3CxTX, x"00000077");
            start(busmode => '1', tcie => '1', errie => '1');

            expect_idle("GROUP6: BUSY cleared within bound (legacy)");
            sb.check_bit("GROUP6: model ACKed the address (legacy)", model_obs_addr_acked, '1');
            sb.check_true("GROUP6: model captured exactly 1 legacy byte", model_obs_wcount = 1);
            sb.check_slv("GROUP6: legacy write byte captured 0x77", model_obs_wdata(0), x"77");
            expect_sr_bit("GROUP6: TCIF set (legacy)", SrBitTCIF, '1');
            clear_flags(x"0000000E");
        end procedure;

        -- Group 7: wrong parity from the controller side
        procedure test_parity is
        begin
            report "=== GROUP 7: parity-mismatch injection ===";
            set_target(corrupt => true);
            bus_write(clk, pbus, SlotI3CxTX, x"0000005A");
            start(tcie => '1', errie => '1');

            expect_idle("GROUP7: BUSY cleared within bound");
            sb.check_slv("GROUP7: model still captured the real byte 0x5A", model_obs_wdata(0), x"5A");
            sb.check_bit("GROUP7: injected parity mismatch observed (obs_wparity_ok=0)", model_obs_wparity_ok(0), '0');
            clear_flags(x"0000000E");
        end procedure;

        -- Measures one low phase of SCL in the header and one in the data of a write
        procedure measure_bit_rates(
            odbr : std_logic_vector(7 downto 0);
            ppbr : std_logic_vector(7 downto 0);
            got  : out boolean;
            t_od : out time;
            t_pp : out time) is
            variable ok : boolean;
        begin
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"000000AA");
            start(odbr => odbr, ppbr => ppbr);
            i3c_measure_low(scl_bus, 300 * PERIOD, got, t_od);
            -- The running transfer keeps the dividers it was launched with
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(odbr => x"09", ppbr => x"09"));
            for i in 2 to 12 loop
                i3c_measure_low(scl_bus, 300 * PERIOD, ok, t_pp);
                got := got and ok;
            end loop;
            expect_idle("GROUP8: BUSY cleared within bound");
            clear_flags(x"0000000E");
        end procedure;

        -- Group 8: the SCL period follows the dividers
        procedure test_bit_rate is
            variable got_a : boolean;
            variable got_b : boolean;
            variable od_a  : time;
            variable od_b  : time;
            variable pp_a  : time;
            variable pp_b  : time;
        begin
            report "=== GROUP 8: ODBR/PPBR baud sanity ===";
            measure_bit_rates(x"02", x"20", got_a, od_a, pp_a);
            measure_bit_rates(x"20", x"02", got_b, od_b, pp_b);
            sb.check_true("GROUP8: both SCL half-periods measured", got_a and got_b);
            sb.check_true("GROUP8: SCL half-period changes when ODBR/PPBR are swapped", od_a /= od_b);
            -- A low phase is two quarter bits of one divider step each
            sb.check_true("GROUP8: header low phase follows ODBR", od_a = 6 * PERIOD and od_b = 66 * PERIOD);
            sb.check_true("GROUP8: data low phase follows PPBR", pp_a = 66 * PERIOD and pp_b = 6 * PERIOD);
        end procedure;

        -- Group 9: launch guards
        procedure test_launch_guards is
            variable txn_before : natural;
            variable done_ok    : boolean;
        begin
            report "=== GROUP 9: launch guards ===";
            -- A CMD write does nothing while I3CEN is 0
            txn_before := model_obs_txn_count;
            bus_write(clk, pbus, SlotI3CxCR, x"00000000");
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd("1010000", dlen => x"01"));
            wait for 10 * PERIOD;
            expect_sr_bit("GROUP9a: BUSY stays 0 with I3CEN=0", SrBitBUSY, '0');
            sb.check_true("GROUP9a: model transaction count unchanged", model_obs_txn_count = txn_before);

            -- A CMD write during a transaction is ignored
            txn_before := model_obs_txn_count;
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"000000C1");
            -- Small dividers, so that BUSY is high before the second CMD write
            start(dlen => 3);
            wait for 3 * PERIOD;
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd("1010000", dlen => x"01"));

            -- Feed the remaining bytes of the running write
            i3c_wait_sr_bit(clk, pbus, rdata_out, SrBitTXEIF, '1', done_ok);
            if done_ok then
                feed_byte(x"C2");
            end if;
            i3c_wait_sr_bit(clk, pbus, rdata_out, SrBitTXEIF, '1', done_ok);
            if done_ok then
                feed_byte(x"C3");
            end if;

            expect_idle("GROUP9b: BUSY cleared within bound");
            sb.check_true("GROUP9b: exactly one transaction ran", model_obs_txn_count = txn_before + 1);
            clear_flags(x"0000000E");
        end procedure;

        -- Group 10: interrupts
        procedure test_interrupts is
        begin
            report "=== GROUP 10: interrupts ===";
            -- TC interrupt
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"000000D1");
            start(tcie => '1');
            expect_idle("GROUP10a: BUSY cleared within bound");
            sb.check_bit("GROUP10a: irq_tc asserted (TCIF & TCIE)", irq_tc, '1');
            clear_flags(sr_mask(SrBitTCIF));
            sb.check_bit("GROUP10a: irq_tc cleared after TCIF W1C", irq_tc, '0');
            clear_flags(x"0000000E");

            -- RX interrupt
            set_target;
            start(rnw => '1', rxfie => '1');
            expect_idle("GROUP10b: BUSY cleared within bound");
            sb.check_bit("GROUP10b: irq_rxf asserted (RXFULL & RXFIE)", irq_rxf, '1');
            clear_flags(sr_mask(SrBitRXFULL));
            sb.check_bit("GROUP10b: irq_rxf cleared after RXFULL W1C", irq_rxf, '0');
            clear_flags(x"0000000E");

            -- Error interrupt after an address that no target has
            set_target;
            bus_write(clk, pbus, SlotI3CxTX, x"000000D2");
            start("1010001", errie => '1');
            expect_idle("GROUP10c: BUSY cleared within bound");
            sb.check_bit("GROUP10c: irq_nack asserted (ANACK & ERRIE)", irq_nack, '1');
            clear_flags(sr_mask(SrBitANACK));
            sb.check_bit("GROUP10c: irq_nack cleared after ANACK W1C", irq_nack, '0');
            clear_flags(x"0000001E");
        end procedure;

        -- Group 12: ENTDAA, where A wins the first round, B the second, and the third is refused
        procedure test_entdaa is
            variable rdw    : std_logic_vector(31 downto 0);
            variable before : natural;
        begin
            before := daa_count;
            report "=== GROUP 12: ENTDAA two-target assignment ===";
            -- Keep the first target out of the assignment
            cfg_daa_enable <= false;
            a_enable <= true;
            b_enable <= true;
            wait for 1 ns;

            -- Two free entries with their addresses; entry 1 last, so that it reads back whole
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0001000"));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(1, '0', "0001001"));

            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(tcie => '1', errie => '1', daaie => '1', odbr => x"04"));
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd(daarun => '1', ccop => x"07"));

            expect_idle("GROUP12: ENTDAA run finished within bound");

            -- What the targets saw
            sb.check_bit("GROUP12: model A assigned", a_daa_assigned, '1');
            sb.check_slv("GROUP12: model A got dyn addr 0x08", a_daa_dynaddr, "0001000");
            sb.check_bit("GROUP12: model A assign parity OK", a_daa_parity_ok, '1');
            sb.check_bit("GROUP12: model B assigned", b_daa_assigned, '1');
            sb.check_slv("GROUP12: model B got dyn addr 0x09", b_daa_dynaddr, "0001001");
            sb.check_bit("GROUP12: model B assign parity OK", b_daa_parity_ok, '1');

            -- Flags and interrupt
            bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
            sb.check_bit("GROUP12: DAADONE set", rdw(SrBitDAADONE), '1');
            sb.check_bit("GROUP12: DAAFULL set", rdw(SrBitDAAFULL), '1');
            sb.check_bit("GROUP12: irq_daa asserted (DAADONE & DAAIE)", irq_daa, '1');
            sb.check_true("GROUP12: irq_daa rose once", daa_count = before + 1);
            sb.check_true("GROUP12: DAADONE came with TCIF, before the STOP", daa_rose = tc_rose and daa_left = 1);

            -- Entry 1, with the bits that hardware set
            bus_read(clk, pbus, rdata_out, SlotI3CxDAT, rdw);
            sb.check_bit("GROUP12: entry1 EVALID set by HW", rdw(3), '1');
            sb.check_bit("GROUP12: entry1 DYNVALID set by HW", rdw(11), '1');
            sb.check_slv("GROUP12: entry1 DYNADDR = 0x09", rdw(10 downto 4), "0001001");
            expect_reg("GROUP12: entry1 PID[31:0] = 0x0000000B", SlotI3CxDATPID, x"0000000B");
            bus_read(clk, pbus, rdata_out, SlotI3CxDATINFO, rdw);
            sb.check_slv("GROUP12: entry1 DCR = 0x44", rdw(31 downto 24), x"44");
            sb.check_slv("GROUP12: entry1 BCR = 0x33", rdw(23 downto 16), x"33");
            sb.check_slv("GROUP12: entry1 PID[47:32] = 0xB000", rdw(15 downto 0), x"B000");

            -- Entry 0: selecting it rewrites its software fields only
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0001000"));
            expect_reg("GROUP12: entry0 PID[31:0] = 0x0000000A", SlotI3CxDATPID, x"0000000A");
            bus_read(clk, pbus, rdata_out, SlotI3CxDATINFO, rdw);
            sb.check_slv("GROUP12: entry0 DCR = 0x22", rdw(31 downto 24), x"22");
            sb.check_slv("GROUP12: entry0 BCR = 0x11", rdw(23 downto 16), x"11");
            sb.check_slv("GROUP12: entry0 PID[47:32] = 0xA000", rdw(15 downto 0), x"A000");

            -- The interrupt follows DAADONE, not DAAFULL
            clear_flags(sr_mask(SrBitDAADONE));
            sb.check_bit("GROUP12: irq_daa cleared after DAADONE W1C", irq_daa, '0');
            expect_sr_bit("GROUP12: DAAFULL still set (independent W1C)", SrBitDAAFULL, '1');
            clear_flags(x"0000018E");
            expect_sr_bit("GROUP12: DAAFULL cleared after W1C", SrBitDAAFULL, '0');
        end procedure;

        -- Group 12b: a write to the address just assigned to target A
        procedure test_assigned_write is
        begin
            report "=== GROUP 12b: directed write to assigned dyn addr ===";
            bus_write(clk, pbus, SlotI3CxTX, x"0000003C");
            start("0001000", tcie => '1', errie => '1', txeie => '1');
            expect_idle("GROUP12b: BUSY cleared within bound");
            sb.check_bit("GROUP12b: model A ACKed its dynamic address", a_obs_addr_acked, '1');
            sb.check_true("GROUP12b: model A captured 1 byte", a_obs_wcount = 1);
            sb.check_slv("GROUP12b: model A captured 0x3C", a_obs_wdata(0), x"3C");
            expect_sr_bit("GROUP12b: ANACK NOT set (address was live)", SrBitANACK, '0');
            clear_flags(x"0000000E");
        end procedure;

        -- Group 13: SETDASA gives a target with a static address a dynamic one
        procedure test_setdasa is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 13: SETDASA ===";
            cfg_target_addr <= "1010101";
            cfg_daa_enable  <= true;
            wait for 1 ns;

            -- Entry 2: static and dynamic address, not yet marked as assigned
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(2, '0', "0001010", '0', "1010101", '1'));

            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(errie => '1', odbr => x"01"));
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd("1010101", dasa => '1', ccop => x"87"));

            expect_idle("GROUP13: SETDASA run finished within bound");
            sb.check_bit("GROUP13: model ACKed its static address", model_obs_addr_acked, '1');
            sb.check_true("GROUP13: model captured the address byte", model_obs_wcount = 1);
            sb.check_slv("GROUP13: model got (dyn addr << 1) = 0x14", model_obs_wdata(0), x"14");

            -- Hardware marks the address as assigned
            bus_read(clk, pbus, rdata_out, SlotI3CxDAT, rdw);
            sb.check_bit("GROUP13: entry2 DYNVALID set by HW", rdw(11), '1');
            sb.check_slv("GROUP13: entry2 DYNADDR = 0x0A", rdw(10 downto 4), "0001010");
            sb.check_bit("GROUP13: entry2 STATVALID still set", rdw(19), '1');
            sb.check_slv("GROUP13: entry2 STATADDR = 0x55", rdw(18 downto 12), "1010101");
            clear_flags(x"0000000E");
        end procedure;

        -- Runs a SETDASA and checks that its done flag comes once, at the end
        procedure expect_daadone(
            tag     : string;
            addr    : std_logic_vector(6 downto 0);
            refused : std_logic) is
            variable before : natural;
        begin
            clear_flags(SR_ALL_FLAGS);
            before := daa_count;
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(tcie => '1', daaie => '1'));
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd(addr, dasa => '1', ccop => x"87"));
            expect_flag(tag & ": DAADONE set", SrBitDAADONE);
            sb.check_bit(tag & ": irq_daa asserted (DAADONE & DAAIE)", irq_daa, '1');

            -- Clear the flag at once, so that a second event would show
            clear_flags(sr_mask(SrBitDAADONE));
            sb.check_bit(tag & ": irq_daa cleared after DAADONE W1C", irq_daa, '0');
            expect_idle(tag & ": run finished within bound");
            expect_sr_bit(tag & ": DAADONE stays clear", SrBitDAADONE, '0');
            expect_sr_bit(tag & ": TCIF set", SrBitTCIF, '1');
            expect_sr_bit(tag & ": ANACK only if refused", SrBitANACK, refused);
            sb.check_true(tag & ": irq_daa rose once", daa_count = before + 1);
            sb.check_true(tag & ": DAADONE came with TCIF, before the STOP", daa_rose = tc_rose and daa_left = 1);
        end procedure;

        -- Group 13b: the done flag of SETDASA and its interrupt
        procedure test_daadone is
            variable before : natural;
        begin
            report "=== GROUP 13b: SETDASA done flag ===";
            -- Entry 2 has a target on the bus, entry 3 has none, and 0x2B has no entry
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(3, '0', "0001011", '0', "0101010", '1'));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(2, '0', "0001010", '0', "1010101", '1'));
            expect_daadone("GROUP13b: accepted", "1010101", '0');
            expect_daadone("GROUP13b: refused by the bus", "0101010", '1');
            expect_daadone("GROUP13b: not in the table", "0101011", '1');

            -- The interrupt follows DAAIE while the flag is set
            clear_flags(SR_ALL_FLAGS);
            before := daa_count;
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr);
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd("1010101", dasa => '1', ccop => x"87"));
            expect_idle("GROUP13b: run without DAAIE finished within bound");
            expect_sr_bit("GROUP13b: DAADONE set without DAAIE", SrBitDAADONE, '1');
            sb.check_true("GROUP13b: no irq_daa without DAAIE", irq_daa = '0' and daa_count = before);
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(daaie => '1'));
            wait for PERIOD;
            sb.check_bit("GROUP13b: irq_daa asserted when DAAIE is set", irq_daa, '1');
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr);
            wait for PERIOD;
            sb.check_bit("GROUP13b: irq_daa cleared with DAAIE", irq_daa, '0');

            -- A private write leaves the flag alone
            clear_flags(SR_ALL_FLAGS);
            before := daa_count;
            bus_write(clk, pbus, SlotI3CxTX, x"0000003C");
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(daaie => '1'));
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd("1010101", dlen => x"01"));
            expect_idle("GROUP13b: private write finished within bound");
            expect_sr_bit("GROUP13b: TCIF set by the private write", SrBitTCIF, '1');
            expect_sr_bit("GROUP13b: DAADONE NOT set by the private write", SrBitDAADONE, '0');
            sb.check_true("GROUP13b: no irq_daa from the private write", daa_count = before);

            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(3, '0'));
            clear_flags(SR_ALL_FLAGS);
        end procedure;

        -- Runs a command that a fault may end, checks every flag and interrupt, then runs a plain write
        procedure expect_end(
            tag       : string;
            cmd       : std_logic_vector(31 downto 0);
            want      : std_logic_vector(31 downto 0);
            low_at    : integer := -1;
            silent_at : integer := -1) is
            variable rdw    : std_logic_vector(31 downto 0);
            variable before : natural;
            variable rises  : natural := 0;
        begin
            forget_targets;
            clear_flags(SR_ALL_FLAGS);
            before    := daa_count;
            inj_bit   <= low_at;
            inj_len   <= 19 * PERIOD;
            mute_from <= silent_at;
            fault_arm <= not fault_arm;
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(tcie => '1', errie => '1', daaie => '1'));
            bus_write(clk, pbus, SlotI3CxCMD, cmd);

            -- The done flag comes with the error flag; cleared at once, so that a second event would show
            if want(SrBitDAADONE) = '1' then
                rises := 1;
                expect_flag(tag & ": DAADONE set", SrBitDAADONE);
                sb.check_bit(tag & ": irq_daa asserted", irq_daa, '1');
                bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
                rdw(SrBitBUSY) := '0';
                sb.check_slv(tag & ": flags with DAADONE", rdw, want);
                clear_flags(sr_mask(SrBitDAADONE));
            end if;
            expect_idle(tag & ": run finished within bound");
            expect_reg(tag & ": flags at the end", SlotI3CxSR, want and not sr_mask(SrBitDAADONE));
            sb.check_bit(tag & ": irq_daa at the end", irq_daa, '0');
            sb.check_bit(tag & ": irq_nack follows ANACK", irq_nack, want(SrBitANACK));
            sb.check_bit(tag & ": irq_arb follows ARBLOST", irq_arb, want(SrBitARBLOST));
            sb.check_true(tag & ": irq_daa rises, " & integer'image(rises) & " wanted", daa_count = before + rises);

            -- The next command
            forget_targets;
            clear_flags(SR_ALL_FLAGS);
            bus_write(clk, pbus, SlotI3CxTX, x"000000C3");
            bus_write(clk, pbus, SlotI3CxCMD, i3c_mk_cmd("1010101", dlen => x"01"));
            expect_idle(tag & ": next write finished within bound");
            expect_reg(tag & ": flags of the next write", SlotI3CxSR, sr_mask(SrBitTCIF) or sr_mask(SrBitTXEIF));
            sb.check_true(tag & ": next write arrives", model_obs_wcount = 1 and model_obs_wdata(0) = x"C3");
        end procedure;

        -- Group 13c: every way in which a command ends, and which of them set the done flag
        procedure test_daa_ends is
            constant ENTDAA    : std_logic_vector(31 downto 0) := i3c_mk_cmd(ccc => '1', daarun => '1', ccop => x"07");
            constant SETDASA   : std_logic_vector(31 downto 0) := i3c_mk_cmd("1010101", dasa => '1', ccop => x"87");
            constant BROADCAST : std_logic_vector(31 downto 0) := i3c_mk_cmd(ccc => '1', ccop => x"06");
            constant DIRECT    : std_logic_vector(31 downto 0) :=
                i3c_mk_cmd("1010101", rnw => '1', ccc => '1', cccdir => '1', dlen => x"01", ccop => x"8D");
            constant PRIVATE   : std_logic_vector(31 downto 0) := i3c_mk_cmd("1010101");
            constant NO_STOP   : std_logic_vector(31 downto 0) := x"FFFFFDFF";
            constant DONE      : std_logic_vector(31 downto 0) := sr_mask(SrBitDAADONE);
            constant TC        : std_logic_vector(31 downto 0) := sr_mask(SrBitTCIF);
            constant NACK      : std_logic_vector(31 downto 0) := sr_mask(SrBitTCIF) or sr_mask(SrBitANACK);
            constant LOST      : std_logic_vector(31 downto 0) := sr_mask(SrBitTCIF) or sr_mask(SrBitARBLOST);
        begin
            report "=== GROUP 13c: done flag at every end of a command ===";
            a_enable       <= false;
            b_enable       <= false;
            cfg_daa_enable <= true;
            set_target("1010101");
            -- Entry 2 has a static address, and entry 3 is the only free one
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '1'));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(1, '1'));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(2, '1', "0001010", '0', "1010101", '1'));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(3, '0', "0001011"));

            -- First header refused, with and without a STOP
            expect_end("GROUP13c: SETDASA, header refused", SETDASA, DONE or NACK, silent_at => 0);
            expect_end("GROUP13c: ENTDAA, header refused", ENTDAA, DONE or NACK, silent_at => 0);
            expect_end("GROUP13c: SETDASA, refused, no STOP", SETDASA and NO_STOP, DONE or NACK, silent_at => 0);
            expect_end("GROUP13c: ENTDAA, refused, no STOP", ENTDAA and NO_STOP, DONE or NACK, silent_at => 0);

            -- First header lost at each of its ones
            for i in 0 to 5 loop
                expect_end("GROUP13c: SETDASA, lost at bit " & integer'image(i), SETDASA, DONE or LOST, low_at => i);
                expect_end("GROUP13c: ENTDAA, lost at bit " & integer'image(i), ENTDAA, DONE or LOST, low_at => i);
            end loop;

            -- Refused after the first header
            expect_end("GROUP13c: SETDASA, address refused", SETDASA, DONE or NACK, silent_at => 20);
            expect_end("GROUP13c: ENTDAA, no device left", ENTDAA, DONE or TC, silent_at => 20);
            expect_end("GROUP13c: ENTDAA, new address refused", ENTDAA, DONE or NACK, silent_at => 95);

            -- A refused address leaves the entry free, so the next run fills it
            expect_reg("GROUP13c: entry 3 stays free", SlotI3CxDAT, i3c_mk_dat(3, '0', "0001011"));
            expect_end("GROUP13c: ENTDAA, last entry", ENTDAA, DONE or TC or sr_mask(SrBitDAAFULL));
            expect_end("GROUP13c: ENTDAA, table full", ENTDAA, DONE or TC);

            -- Other commands
            expect_end("GROUP13c: broadcast, header refused", BROADCAST, NACK, silent_at => 0);
            expect_end("GROUP13c: broadcast, header lost", BROADCAST, LOST, low_at => 0);
            expect_end("GROUP13c: direct, address refused", DIRECT, NACK, silent_at => 20);
            expect_end("GROUP13c: private, header refused", PRIVATE, NACK, silent_at => 0);
            expect_end("GROUP13c: private, header lost", PRIVATE, LOST, low_at => 0);
            clear_flags(SR_ALL_FLAGS);
        end procedure;

        -- Group 14: an accepted IBI with a data byte, raised by target A
        procedure test_ibi is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 14: IBI full path (IBIEN=1 + MDB) ===";
            a_enable <= false;
            b_enable <= false;
            cfg_daa_enable <= false;
            wait for 1 ns;

            -- Entry 0 stays valid
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '1', "0001000", '1'));
            -- BCR bit 2 says that a data byte follows
            bus_write(clk, pbus, SlotI3CxDATINFO, x"2204" & x"A000");

            -- Turn IBIs and their interrupt on
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(ibien => '1', errie => '1', ibiie => '1'));

            -- Raise the IBI
            a_ibi_mdb      <= x"5C";
            a_ibi_has_data <= true;
            wait for 1 ns;
            a_ibi_trigger  <= '1';

            -- Wait for the service and its end
            expect_flag("GROUP14: IBI service started (BUSY rose)", SrBitBUSY);
            expect_flag("GROUP14: IBIP set within bound", SrBitIBIP);
            expect_idle("GROUP14: BUSY cleared (STOP, bus recovered)");
            a_ibi_trigger  <= '0';

            -- Interrupt and acknowledge
            sb.check_bit("GROUP14: irq_ibi asserted", irq_ibi, '1');
            sb.check_bit("GROUP14: model A saw the controller ACK", a_obs_ibi_acked, '1');

            -- Captured IBI
            bus_read(clk, pbus, rdata_out, SlotI3CxIBI, rdw);
            sb.check_slv("GROUP14: IBIADDR = 0x08", rdw(6 downto 0), "0001000");
            sb.check_bit("GROUP14: IBIVALID set", rdw(7), '1');
            sb.check_slv("GROUP14: IBIMDB = 0x5C", rdw(15 downto 8), x"5C");
            sb.check_bit("GROUP14: IBIHASDATA set (BCR[2]=1)", rdw(16), '1');
            sb.check_bit("GROUP14: IBIACKED set", rdw(17), '1');
            -- Kept for the negative control
            neg_ibi_mdb := rdw(15 downto 8);

            -- Status flag
            expect_sr_bit("GROUP14: SR.IBIP set", SrBitIBIP, '1');

            -- Clearing the flag also clears the captured IBI and the interrupt
            clear_flags(sr_mask(SrBitIBIP));
            sb.check_bit("GROUP14: irq_ibi cleared after IBIP W1C", irq_ibi, '0');
            expect_sr_bit("GROUP14: SR.IBIP cleared", SrBitIBIP, '0');
            expect_reg("GROUP14: I3CxIBI invalidated on IBIP clear", SlotI3CxIBI, x"00000000");

            -- A normal write still works
            bus_write(clk, pbus, SlotI3CxTX, x"00000046");
            start("0001000", tcie => '1', errie => '1', txeie => '1');
            expect_idle("GROUP14: post-IBI directed write finished");
            sb.check_bit("GROUP14: model A ACKed post-IBI write", a_obs_addr_acked, '1');
            sb.check_slv("GROUP14: model A captured 0x46 post-IBI", a_obs_wdata(0), x"46");
            clear_flags(x"0000000E");
        end procedure;

        -- Group 15: a refused IBI captures nothing and leaves the bus usable
        procedure test_refused_ibi is
        begin
            report "=== GROUP 15: IBI NACK path (IBIEN=0) ===";
            -- Turn IBIs off but leave their interrupt on
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(errie => '1', ibiie => '1'));
            -- The target offers data but must obey the refusal
            a_ibi_has_data <= true;
            wait for 1 ns;
            a_ibi_trigger  <= '1';

            expect_flag("GROUP15: IBI service started (BUSY rose)", SrBitBUSY);
            expect_idle("GROUP15: BUSY cleared (clean NACK STOP)");
            a_ibi_trigger  <= '0';

            sb.check_bit("GROUP15: model A saw the NACK", a_obs_ibi_acked, '0');
            expect_sr_bit("GROUP15: SR.IBIP NOT set (NACKed IBI)", SrBitIBIP, '0');
            sb.check_bit("GROUP15: irq_ibi NOT asserted", irq_ibi, '0');
            expect_reg("GROUP15: I3CxIBI stayed invalid (no capture)", SlotI3CxIBI, x"00000000");

            -- A normal write still works
            bus_write(clk, pbus, SlotI3CxTX, x"00000047");
            start("0001000", tcie => '1', errie => '1', txeie => '1');
            expect_idle("GROUP15: post-NACK directed write finished");
            sb.check_slv("GROUP15: model A captured 0x47 post-NACK", a_obs_wdata(0), x"47");
            clear_flags(x"0000000E");
        end procedure;

        -- One IBI whose START comes at this phase of the clock
        procedure ibi_at_phase(ph : natural) is
            constant TAG    : string := "GROUP16 phase " & integer'image(ph);
            variable rdw    : std_logic_vector(31 downto 0);
            variable before : natural := a_obs_ibi_count;
        begin
            wait until clk = '1';
            wait for (ph * PERIOD) / 8 + 1 ns;
            a_ibi_trigger <= '1';
            expect_flag(TAG & ": IBI service started", SrBitBUSY);
            expect_flag(TAG & ": IBIP set within bound", SrBitIBIP);
            expect_idle(TAG & ": BUSY cleared (STOP)");
            a_ibi_trigger <= '0';
            wait for 10 * PERIOD;

            -- One IBI frame for one trigger
            sb.check_true(
                TAG & ": framer armed exactly once (model saw "
                    & integer'image(a_obs_ibi_count - before) & " IBI frame(s))",
                a_obs_ibi_count = before + 1);
            sb.check_bit(TAG & ": controller ACKed", a_obs_ibi_acked, '1');

            -- The capture is whole every time
            bus_read(clk, pbus, rdata_out, SlotI3CxIBI, rdw);
            sb.check_slv(TAG & ": IBIADDR = 0x08", rdw(6 downto 0), "0001000");
            sb.check_slv(TAG & ": IBIMDB = 0x5C", rdw(15 downto 8), x"5C");
            sb.check_bit(TAG & ": IBIACKED set", rdw(17), '1');
            clear_flags(sr_mask(SrBitIBIP));
            clear_flags(x"0000000E");
        end procedure;

        -- Group 16: an IBI at eight phases of the clock is taken exactly once
        procedure test_ibi_phases is
        begin
            report "=== GROUP 16: IBI arrival phase sweep (8 phases) ===";
            -- Turn IBIs on again
            bus_write(clk, pbus, SlotI3CxCR, i3c_mk_cr(ibien => '1', errie => '1', ibiie => '1'));
            a_ibi_mdb      <= x"5C";
            a_ibi_has_data <= true;
            wait for 1 ns;

            cb_mon_en <= '1';
            for ph in 0 to 7 loop
                ibi_at_phase(ph);
            end loop;
            cb_mon_en <= '0';
            wait for PERIOD;

            sb.check_true(
                "GROUP16: clk_baud monitor not vacuous, saw " & integer'image(cb_pulses) & " high phases",
                cb_pulses >= 8 * 20);
            sb.check_true(
                "GROUP16: no runt on clk_baud over the sweep; narrowest high phase "
                    & time'image(cb_min_high) & " against a whole clk low phase of "
                    & time'image(PERIOD / 2),
                cb_min_high >= PERIOD / 2);
        end procedure;

        -- === Random groups ===
        -- Group 17: transfers with every divider
        procedure test_dividers is
            variable q : i3c_txn_t;
        begin
            report "=== GROUP 17: byte handshakes against every divider ===";
            for k in 0 to 6 loop
                for op in 0 to 3 loop
                    rcase    := 1000 * k + op;
                    q        := write_txn(DIVS_A(k));
                    q.n      := 3;
                    q.rnw    := std_logic(to_unsigned(op, 2)(0));
                    q.legacy := std_logic(to_unsigned(op, 2)(1));
                    for i in 0 to 2 loop
                        tx_b(i) := rbyte;
                    end loop;
                    release_targets;
                    set_target(q.addr, legacy => q.legacy = '1', nread => 3, seed => rbyte);
                    run_txn(q);
                    grade(q, 3, true);
                    quiet(q);
                    if not ended then
                        recover;
                    end if;
                end loop;
            end loop;
        end procedure;

        -- Group 18: an IBI around a launch
        procedure test_ibi_at_launch is
            variable q      : i3c_txn_t;
            variable before : natural;
        begin
            report "=== GROUP 18: an IBI around a launch ===";
            -- The first address wins against the IBI in the header, the second one loses
            for op in 0 to 1 loop
                for d in 0 to 24 loop
                    rcase := 1000 * op + d;
                    recover;
                    q := write_txn(1);
                    if op = 0 then
                        q.addr := "0000100";
                    end if;
                    set_target(q.addr, seed => x"00");
                    wait_falling(clk, 40);
                    tx_b(0) := rbyte;
                    before  := a_obs_ibi_count;
                    ask_ibi(8, (d mod 2) * PERIOD / 2 + 3 ns, x"5A");
                    wait_falling(clk, d / 2);
                    run_beside_ibi(q, before, 1, true, x"5A");
                    quiet(q);
                end loop;
            end loop;
        end procedure;

        -- Group 19: an IBI as soon as the bus is available
        procedure test_ibi_at_bus_free is
            variable q      : i3c_txn_t;
            variable before : natural;
        begin
            report "=== GROUP 19: an IBI as soon as the bus is available ===";
            for k in 0 to 5 loop
                for op in 0 to 2 loop
                    rcase := 1000 * k + op;
                    recover;
                    q     := write_txn(DIVS_B(k));
                    q.rnw := std_logic(to_unsigned(op, 2)(0));
                    if op = 2 then
                        -- No target has this address
                        q.addr := "1010001";
                    end if;
                    set_target(seed => rbyte);
                    tx_b(0) := rbyte;
                    before  := a_obs_ibi_count;
                    launch(q);
                    ask_ibi(20, 0 ns, x"C3");
                    serve(q);
                    grade(q, 1, op /= 2);
                    finish_ibi(q, before, x"C3");
                    quiet(q);
                end loop;
            end loop;
        end procedure;

        -- Group 20: SDA pulled low at every bit
        procedure test_sda_low is
            variable q : i3c_txn_t;
        begin
            report "=== GROUP 20: SDA pulled low at every bit ===";
            for op in 0 to 3 loop
                for d in 0 to 30 loop
                    rcase := 1000 * op + d;
                    recover;
                    q        := write_txn(1, "1111011");
                    q.rnw    := std_logic(to_unsigned(op, 2)(0));
                    q.ccc    := std_logic(to_unsigned(op, 2)(1));
                    q.cccdir := q.rnw;
                    q.op     := x"FF";
                    set_target(q.addr, seed => x"FF");
                    cfg_daa_enable <= q.ccc = '1';
                    tx_b(0)   := x"FF";
                    inj_bit   <= d;
                    inj_len   <= 9 * PERIOD;
                    fault_arm <= not fault_arm;
                    run_txn(q);
                    check_one_end(q);
                    if q.ccc = '0' and d < 7 then
                        check((flags(SrBitARBLOST) = '1') = (q.addr(6 - d) = '1'), "a 1 that reads 0 loses the header");
                    end if;
                    cfg_daa_enable <= false;
                end loop;
            end loop;
        end procedure;

        -- Group 21: targets fall silent, and I3CEN cleared, at every point
        procedure test_lost_transfers is
            variable q : i3c_txn_t;
        begin
            report "=== GROUP 21: targets fall silent, and I3CEN cleared, at every point ===";
            a_enable <= false;
            for op in 0 to 5 loop
                for d in 0 to 40 loop
                    for kind in 0 to 1 loop
                        rcase := 1000 * op + 10 * d + kind;
                        recover;
                        -- Write, read, legacy write, legacy read, CCC read, address assignment
                        q := TXN0;
                        if op = 5 then
                            q := entdaa_txn;
                        else
                            q.n      := 2;
                            q.rnw    := to_sl(op = 1 or op = 3);
                            q.legacy := to_sl(op = 2 or op = 3);
                        end if;
                        if op = 4 then
                            q.ccc    := '1';
                            q.cccdir := '1';
                            q.op     := x"8A";
                        end if;
                        q.od    := d mod 2;
                        cfg_pid <= x"5" & "00000000" & x"0000" & rbyte & x"33C";
                        forget_targets;
                        cfg_daa_enable <= q.ccc = '1';
                        set_target(q.addr, legacy => q.legacy = '1', nread => 2, seed => rbyte);
                        bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0011000"));
                        for i in 1 to 3 loop
                            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(i, '1', "0011000"));
                        end loop;
                        if kind = 0 then
                            mute_from <= 3 * d;
                        elsif op = 5 then
                            q.stop_at := 1 + 11 * d + rand.int(0, 10);
                        else
                            q.stop_at := 1 + 3 * d + rand.int(0, 2);
                        end if;
                        fault_arm <= not fault_arm;
                        run_txn(q);
                        if not stopped then
                            check_one_end(q);
                        end if;
                        cfg_daa_enable <= false;
                    end loop;
                end loop;
            end loop;
            recover;
        end procedure;

        -- Checks an ENTDAA run: the lowest PIDs take the free entries in order
        procedure daa_check(
            want : natural;
            free : natural) is
            type pid_arr is array (0 to 2) of std_logic_vector(63 downto 0);
            variable pid   : pid_arr;
            variable got   : std_logic_vector(0 to 2);
            variable adr   : std_logic_vector(20 downto 0);
            variable rank  : natural;
            variable total : natural;
            variable slot  : natural;
            variable d     : std_logic_vector(31 downto 0);
        begin
            pid(0) := x"A0000000000A1122";
            pid(1) := b_pid & x"3344";
            pid(2) := cfg_pid & x"0000";
            got := a_daa_assigned & b_daa_assigned & m_daa_assigned;
            adr := a_daa_dynaddr & b_daa_dynaddr & m_daa_dynaddr;
            total := 0;
            for i in 0 to 2 loop
                if to_unsigned(want, 3)(i) = '1' then
                    total := total + 1;
                    rank  := 0;
                    for j in 0 to 2 loop
                        if to_unsigned(want, 3)(j) = '1' and pid(j) < pid(i) then
                            rank := rank + 1;
                        end if;
                    end loop;
                    check(
                        (got(i) = '1') = (rank < free),
                        "target " & integer'image(i) & " assigned while entries last");
                    if rank < free then
                        slot := 4 - free + rank;
                        check(
                            adr(20 - 7 * i downto 14 - 7 * i) = std_logic_vector(to_unsigned(32 + slot, 7)),
                            "target " & integer'image(i) & " takes entry " & integer'image(slot));
                        bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(slot, '1'));
                        bus_read(clk, pbus, rdata_out, SlotI3CxDATPID, d);
                        check(d = pid(i)(47 downto 16), "captured PID[31:0]");
                        bus_read(clk, pbus, rdata_out, SlotI3CxDATINFO, d);
                        check(
                            d = pid(i)(7 downto 0) & pid(i)(15 downto 8) & pid(i)(63 downto 48),
                            "captured PID, BCR, DCR");
                    end if;
                end if;
            end loop;
            check(flags(SrBitTCIF) = '1', "ENTDAA sets I3CTCIF");
            check(flags(SrBitDAADONE) = '1', "ENTDAA sets I3CDAADONE, also without a target");
            check((flags(SrBitDAAFULL) = '1') = (total > 0 and free > 0), "I3CDAAFULL");
        end procedure;

        -- Group 22: ENTDAA with every number of targets and free entries
        procedure test_entdaa_sizes is
            variable q       : i3c_txn_t;
            variable dynaddr : std_logic_vector(6 downto 0);
        begin
            report "=== GROUP 22: ENTDAA, 0 to 3 targets against 0 to 4 free entries ===";
            for want in 0 to 7 loop
                for free in 0 to 4 loop
                    rcase := 1000 * want + free;
                    recover;
                    forget_targets;
                    a_enable       <= to_unsigned(want, 3)(0) = '1';
                    b_enable       <= to_unsigned(want, 3)(1) = '1';
                    cfg_daa_enable <= to_unsigned(want, 3)(2) = '1';
                    -- A leading 0 in the PID holds SDA low if the frame stops there
                    b_pid          <= '0' & rbyte & rbyte & rbyte & rbyte & rbyte & "0000001";
                    cfg_pid        <= '0' & rbyte & rbyte & rbyte & rbyte & rbyte & "0000010";
                    for i in 0 to 3 loop
                        if i < 4 - free then
                            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(i, '1'));
                        else
                            dynaddr := std_logic_vector(to_unsigned(32 + i, 7));
                            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(i, '0', dynaddr));
                        end if;
                    end loop;
                    q    := entdaa_txn;
                    q.od := rand.int(0, 3);
                    q.pp := rand.int(0, 3);
                    run_txn(q);
                    daa_check(want, free);
                    cfg_daa_enable <= false;
                    quiet(q);
                end loop;
            end loop;
            a_enable <= true;
            assign_a;
        end procedure;

        -- Group 23: register writes on every cycle of a transaction
        procedure test_writes_in_frame is
            variable q          : i3c_txn_t;
            variable rdw        : std_logic_vector(31 downto 0);
            variable txn_before : natural;
            variable turned     : boolean;
        begin
            report "=== GROUP 23: register writes on every cycle of a transaction ===";
            for kind in 0 to 3 loop
                turned := false;
                for d in 1 to 90 loop
                    rcase := 1000 * kind + d;
                    q     := TXN0;
                    if kind = 3 then
                        -- One free entry, so the run captures one target and stops
                        forget_targets;
                        q              := entdaa_txn;
                        a_enable       <= false;
                        cfg_daa_enable <= true;
                        bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0100000"));
                    else
                        set_target(q.addr, seed => rbyte);
                    end if;
                    tx_b(0)    := rbyte;
                    txn_before := model_obs_txn_count;
                    launch(q);
                    if kind = 3 then
                        -- Around the capture
                        wait_falling(clk, 380 + d - (cyc - c0));
                    else
                        wait_falling(clk, d);
                    end if;
                    case kind is
                        -- A launch is refused while busy, else it runs whole
                        when 0 =>
                            q.n := 0;
                            bus_write(clk, pbus, SlotI3CxCMD, cmd_of(q));
                            bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
                            serve(q);
                            wait_falling(clk, 20);
                            check(
                                ended and (model_obs_txn_count = txn_before + 2
                                    or (model_obs_txn_count = txn_before + 1 and not turned)),
                                "none or one more frame");
                            turned := model_obs_txn_count = txn_before + 2;
                            check(not turned or rdw(SrBitBUSY) = '1', "an accepted launch reads busy");
                        -- A clear before the event leaves the flag, a later one takes it
                        when 1 =>
                            bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitTCIF));
                            c0 := cyc;
                            serve(q);
                            bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
                            check(rdw(SrBitTCIF) = '1' or model_obs_txn_count = txn_before + 1, "the frame ran");
                            check(rdw(SrBitTCIF) = '0' or not turned, "a cleared I3CTCIF stays clear");
                            turned := rdw(SrBitTCIF) = '0';
                        when 2 =>
                            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(3, '1', "1010101", stataddr => "0101010"));
                            bus_read(clk, pbus, rdata_out, SlotI3CxDAT, rdw);
                            check(rdw = x"0002A55B", "DAT entry 3 written, got " & hex(rdw));
                            serve(q);
                            grade(q, 1, true);
                        when others =>
                            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(3, '1', "1010101", stataddr => "0101010"));
                            bus_write(clk, pbus, SlotI3CxDATPID, x"13579BDF");
                            serve(q);
                            check(m_daa_assigned = '1' and m_daa_dynaddr = "0100000", "the target takes entry 0");
                            bus_read(clk, pbus, rdata_out, SlotI3CxDATPID, rdw);
                            check(rdw = x"13579BDF", "DAT entry 3 keeps the written PID");
                            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '1'));
                            bus_read(clk, pbus, rdata_out, SlotI3CxDATPID, rdw);
                            check(rdw = cfg_pid(31 downto 0), "DAT entry 0 keeps the captured PID");
                    end case;
                    quiet(q);
                end loop;
                check(kind > 1 or turned, "the sweep reaches the end of the transaction");
            end loop;
            assign_a;
        end procedure;

        -- Draws a transaction, the number of bytes the target has, and whether a target answers
        procedure draw_transfer(
            q     : out i3c_txn_t;
            nread : out natural;
            hit   : out boolean) is
        begin
            q      := TXN0;
            hit    := rand.int(0, 7) /= 0;
            q.addr := (
                0      => to_sl(rand.chance(50)),
                2      => '1',
                3      => to_sl(rand.chance(50)),
                4      => to_sl(rand.chance(50)),
                others => '0'
            );
            q.rnw    := to_sl(rand.chance(50));
            q.legacy := to_sl(rand.chance(25));
            q.sdapp  := to_sl(rand.chance(80));
            q.ibien  := to_sl(rand.chance(75));
            q.ccc    := to_sl(rand.chance(20)) and not q.legacy;
            q.cccdir := to_sl(rand.chance(50)) and q.ccc;
            q.op     := rbyte;
            q.n      := rand.int(0, 6);
            q.od     := rand.int(0, 3);
            q.pp     := rand.int(0, 3);
            q.stop   := to_sl(rand.chance(80)) or q.ccc;
            q.noise  := rand.chance(50);
            if rand.int(0, 7) = 0 then
                q.od := rand.int(0, 60);
            end if;
            if rand.int(0, 3) = 0 then
                q.gap := rand.int(0, 60);
            end if;
            if q.ccc = '1' and q.cccdir = '0' then
                q.rnw := '0';
                hit   := true;
            end if;
            nread := 1;
            if q.rnw = '1' then
                q.n   := rand.int(1, 6);
                nread := rand.int(1, q.n);
            end if;
            for i in tx_b'range loop
                tx_b(i) := rbyte;
            end loop;
        end procedure;

        -- Runs a transaction with a low SDA, silent targets or a cleared I3CEN at a random point
        procedure run_with_fault(t : i3c_txn_t) is
            variable q : i3c_txn_t := t;
        begin
            case rand.int(0, 2) is
                when 0 =>
                    inj_bit <= rand.int(0, 70);
                    inj_len <= (4 * slow(q) + 1) * PERIOD;
                when 1 =>
                    mute_from <= rand.int(0, 70);
                when others =>
                    q.stop_at := rand.int(1, 300 * slow(q));
            end case;
            fault_arm <= not fault_arm;
            run_txn(q);
            if not stopped then
                check_one_end(q);
            end if;
            recover;
        end procedure;

        -- Runs a transaction, and ends one without a STOP by a repeated START
        procedure run_undisturbed(
            t     : i3c_txn_t;
            nread : natural;
            hit   : boolean) is
            variable q : i3c_txn_t := t;
        begin
            run_txn(q);
            grade(q, nread, hit);
            bus_write(clk, pbus, SlotI3CxSR, SR_ALL_FLAGS);
            if q.stop = '0' then
                q.stop := '1';
                run_txn(q, '1');
                grade(q, nread, hit);
            end if;
            quiet(q);
        end procedure;

        -- Runs a transaction with an IBI near it
        procedure run_near_ibi(
            t     : i3c_txn_t;
            nread : natural;
            hit   : boolean) is
            variable q      : i3c_txn_t := t;
            variable mdb    : std_logic_vector(7 downto 0);
            variable before : natural;
        begin
            q.noise := false;
            q.stop  := '1';
            mdb     := rbyte;
            before  := a_obs_ibi_count;
            bus_write(clk, pbus, SlotI3CxCR, cr_of(q));
            ask_ibi(rand.int(0, 60), rand.int(0, 39) * 1 ns, mdb);
            wait_falling(clk, rand.int(0, 60));
            run_beside_ibi(q, before, nread, hit, mdb);
            quiet(q);
        end procedure;

        -- Group 24: random transactions, some with an IBI or a fault
        procedure test_random is
            variable q     : i3c_txn_t;
            variable nread : natural;
            variable hit   : boolean;
        begin
            report "=== GROUP 24: random transactions, seed " & integer'image(STRESS_SEED) & " ===";
            for it in 1 to STRESS_ITERS loop
                rcase := it;
                draw_transfer(q, nread, hit);
                set_target(q.addr, legacy => q.legacy = '1', nread => nread, seed => rbyte);
                if not hit then
                    cfg_target_addr <= "1100001";
                end if;
                cfg_daa_enable <= q.ccc = '1';
                wait_falling(clk, rand.int(1, 40));

                case rand.int(0, 9) is
                    when 0 to 2 => run_near_ibi(q, nread, hit);
                    when 3 to 5 => run_with_fault(q);
                    when others => run_undisturbed(q, nread, hit);
                end case;
                exit when sb.errors > 20;
            end loop;
            cfg_daa_enable <= false;
        end procedure;

        -- Group 25: a launch on every cycle around the end of a transaction
        procedure test_launch_at_end is
            variable q          : i3c_txn_t;
            variable txn_before : natural;
            variable len        : natural;
            variable frames     : natural;
        begin
            report "=== GROUP 25: a launch on every cycle around the end of a transaction ===";
            for k in 0 to 5 loop
                len := 0;
                for d in -8 to 4 * DIVS_C(k) + 12 loop
                    rcase := 1000 * k + d + 8;
                    q     := write_txn(DIVS_C(k));
                    q.n   := 0;
                    set_target(q.addr, seed => rbyte);
                    txn_before := model_obs_txn_count;
                    launch(q);
                    -- The first run measures the frame
                    if len = 0 then
                        wait until model_obs_txn_count /= txn_before;
                        len := cyc - c0;
                    else
                        wait_falling(clk, len + d - 1);
                        bus_write(clk, pbus, SlotI3CxCMD, cmd_of(q));
                        -- An accepted launch must have finished when BUSY falls
                        pbus.addr_periph <= std_logic_vector(to_unsigned(SlotI3CxSR, 6));
                        pbus.en_mem      <= '0';
                        loop
                            wait_falling(clk, 1);
                            exit when rdata_out(SrBitBUSY) = '0';
                        end loop;
                        pbus.en_mem <= '1';
                        frames      := model_obs_txn_count - txn_before;
                        wait_falling(clk, 4 * len / 2);
                        check(model_obs_txn_count = txn_before + frames, "BUSY fell before the launched frame ended");
                        check(frames = 1 or frames = 2, "one or two frames");
                        check(d > -8 or frames = 1, "the sweep starts inside the frame");
                        check(d < 4 * DIVS_C(k) + 12 or frames = 2, "the sweep ends after it");
                    end if;
                    bus_write(clk, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                    quiet(q);
                end loop;
            end loop;
        end procedure;

        -- Group 26: an I3CIBIP clear on every cycle around the next capture
        procedure test_ibi_clear is
            variable q       : i3c_txn_t;
            variable rdw     : std_logic_vector(31 downto 0);
            variable before  : natural;
            variable len     : natural;
            variable t_clear : time;
            variable kept    : boolean;
            variable lost    : boolean;
        begin
            report "=== GROUP 26: an I3CIBIP clear on every cycle around the next capture ===";
            assign_a;
            for k in 0 to 2 loop
                lost := false;
                kept := false;
                len  := 0;
                for d in 0 to 12 + 4 * DIVS_C(k) loop
                    rcase := 1000 * k + d;
                    q     := write_txn(DIVS_C(k));
                    bus_write(clk, pbus, SlotI3CxCR, cr_of(q));
                    for i in 1 to 2 loop
                        before := a_obs_ibi_count;
                        ask_ibi(0, 0 ns, std_logic_vector(to_unsigned(16#50# + i, 8)));
                        c0 := cyc;
                        if i = 2 and len /= 0 then
                            wait_falling(clk, len + d - 8);
                            bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitIBIP));
                            t_clear := now - PERIOD / 2;
                        end if;
                        if a_obs_ibi_count = before then
                            wait until a_obs_ibi_count /= before for 5000 * PERIOD * slow(q);
                        end if;
                        if i = 2 and len = 0 then
                            len   := cyc - c0 - integer((now - ibi_cap) / PERIOD);
                            t_clear := 0 ns;
                        end if;
                        wait_falling(clk, 10 + 4 * slow(q));
                        -- Otherwise the second IBI is refused
                        if i = 1 then
                            bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitIBIP));
                            wait_falling(clk, 10);
                        end if;
                    end loop;
                    bus_read(clk, pbus, rdata_out, SlotI3CxSR, rdw);
                    check(ibi_cap_mdb = x"52", "a capture that meets the clear is lost");
                    check(rdw(SrBitIBIP) = '1' or t_clear > ibi_cap, "a capture after the clear is lost");
                    check(rdw(SrBitIBIP) = '0' or t_clear < ibi_cap, "a clear after the capture takes it");
                    if rdw(SrBitIBIP) = '1' then
                        kept := true;
                        bus_read(clk, pbus, rdata_out, SlotI3CxIBI, rdw);
                        check(rdw = i3c_ibi_word(a_daa_dynaddr, x"52"), "the second snapshot, got " & hex(rdw));
                    else
                        lost := true;
                    end if;
                    quiet(q);
                end loop;
                check(kept and lost, "the sweep covers both sides of the capture");
            end loop;
        end procedure;

        -- Software writes to the device table land
        procedure check_table_writes(k : natural) is
            variable rdw  : std_logic_vector(31 downto 0);
            variable wd   : std_logic_vector(31 downto 0);
            variable info : std_logic_vector(31 downto 0);
        begin
            for i in 0 to 11 loop
                rcase := 1000 * k + 20 + i;
                info  := rbyte & rbyte & rbyte & rbyte;
                wd    := i3c_mk_dat(i mod 4, info(0), info(7 downto 1), info(8), info(15 downto 9), info(16));
                bus_write(ClkMem, pbus, SlotI3CxDAT, wd);
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxDAT, rdw);
                check(rdw = wd, "an I3CxDAT write lands");
                bus_write(ClkMem, pbus, SlotI3CxDATPID, info);
                bus_write(ClkMem, pbus, SlotI3CxDATINFO, not info);
                wait for rand.int(0, 39) * 1 ns;
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxDATPID, rdw);
                check(rdw = info, "an I3CxDATPID write lands");
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxDATINFO, rdw);
                check(rdw = not info, "an I3CxDATINFO write lands");
            end loop;
        end procedure;

        -- The table holds the result of an assignment when the TC flag is set
        procedure check_table_results(k : natural) is
            variable q    : i3c_txn_t;
            variable rdw  : std_logic_vector(31 downto 0);
            variable info : std_logic_vector(31 downto 0);
        begin
            cfg_target_addr <= "1010101";
            -- SETDASA to entry 1, then ENTDAA of entry 0
            for entry in 1 downto 0 loop
                rcase := 1000 * k + 40 + entry;
                forget_targets;
                cfg_daa_enable <= entry = 1;
                q        := write_txn(0, "1010101");
                q.n      := 0;
                q.ccc    := '1';
                q.dasa   := to_sl(entry = 1);
                q.daarun := not q.dasa;
                q.op     := q.dasa & "0000111";
                for i in 0 to 3 loop
                    bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(i, '1'));
                end loop;
                bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(entry, q.dasa, "0001010", '0', "1010101", q.dasa));
                bus_write(ClkMem, pbus, SlotI3CxDATINFO, x"00000000");
                bus_write(ClkMem, pbus, SlotI3CxCR, cr_of(q));
                bus_write(ClkMem, pbus, SlotI3CxCMD, cmd_of(q));
                await_flag(SrBitTCIF, "I3CTCIF of the assignment");
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, rdw);
                check(rdw(SrBitDAADONE) = '1', "I3CDAADONE of the assignment");
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxDAT, rdw);
                check(rdw(11 downto 3) = "100010101", "the assigned entry is valid, got " & hex(rdw));
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxDATINFO, rdw);
                info := x"2211A000" when entry = 0 else x"00000000";
                check(rdw = info, "the captured DCR, BCR and PID, got " & hex(rdw));
                check(entry = 1 or a_daa_dynaddr = "0001010", "ENTDAA assigns the address of the free entry");
                bus_write(ClkMem, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                await_idle(rdw);
            end loop;
            bus_write(ClkMem, pbus, SlotI3CxDATINFO, INFO_A);
            cfg_daa_enable <= false;
        end procedure;

        -- Writes and reads by software that waits for each flag, then clears it
        procedure check_transfers(k : natural) is
            variable q        : i3c_txn_t;
            variable rdw      : std_logic_vector(31 downto 0);
            variable t_launch : time;
        begin
            for op in 0 to 3 loop
                rcase := 1000 * k + op;
                q     := write_txn(3 * (op / 2));
                q.n   := 4;
                q.rnw := std_logic(to_unsigned(op, 2)(0));
                set_target(q.addr, nread => 4, seed => rbyte);
                bus_write(ClkMem, pbus, SlotI3CxCR, cr_of(q));
                tx_b(0) := rbyte;
                bus_write(ClkMem, pbus, SlotI3CxTX, x"000000" & tx_b(0));
                bus_write(ClkMem, pbus, SlotI3CxCMD, cmd_of(q));
                t_launch := now - mem_per / 2;
                for i in 0 to 3 loop
                    if q.rnw = '1' then
                        await_flag(SrBitRXFULL, "I3CRXFULL " & integer'image(i));
                        bus_read(ClkMem, pbus, rdata_out, SlotI3CxRX, rdw);
                        check(rdw(7 downto 0) = i3c_read_pattern(q.addr, cfg_read_seed, i), "the byte read");
                        bus_write(ClkMem, pbus, SlotI3CxSR, sr_mask(SrBitRXFULL));
                    else
                        await_flag(SrBitTXEIF, "I3CTXEIF " & integer'image(i));
                        bus_write(ClkMem, pbus, SlotI3CxSR, sr_mask(SrBitTXEIF));
                        if i < 3 then
                            tx_b(i + 1) := rbyte;
                            bus_write(ClkMem, pbus, SlotI3CxTX, x"000000" & tx_b(i + 1));
                        end if;
                    end if;
                end loop;
                await_flag(SrBitTCIF, "I3CTCIF");
                bus_write(ClkMem, pbus, SlotI3CxSR, sr_mask(SrBitTCIF));
                await_idle(rdw);
                check(
                    busy_rise - t_launch > PERIOD and busy_rise - t_launch < 3 * PERIOD,
                    "the framer acts on a launch after two SMCLK edges, not " & time'image(busy_rise - t_launch));
                check(
                    q.rnw = '1' or (model_obs_wcount = 4 and model_obs_wdata(0 to 3) = tx_b(0 to 3)),
                    "the bytes written");
            end loop;
        end procedure;

        -- Each IBI is recorded once, however slowly the controller leaves
        procedure check_ibis(k : natural) is
            variable rdw : std_logic_vector(31 downto 0);
            variable mdb : std_logic_vector(7 downto 0);
        begin
            for i in 1 to 2 loop
                rcase := 1000 * k + 10 + i;
                mdb   := std_logic_vector(to_unsigned(16#60# + i, 8));
                ask_ibi(0, 0 ns, mdb);
                await_flag(SrBitIBIP, "I3CIBIP");
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxIBI, rdw);
                check(rdw = i3c_ibi_word(a_daa_dynaddr, mdb), "the IBI snapshot, got " & hex(rdw));
                bus_write(ClkMem, pbus, SlotI3CxSR, sr_mask(SrBitIBIP));
                wait_falling(clk, 100);
                await_idle(rdw);
                check(rdw = x"00000000", "one IBI is recorded once, I3CxSR = " & hex(rdw));
            end loop;
        end procedure;

        -- A launch written while idle runs once, even if an IBI comes first
        procedure check_launches(
            k : natural;
            q : i3c_txn_t) is
            variable rdw     : std_logic_vector(31 downto 0);
            variable refused : boolean;
        begin
            for d in 0 to 19 loop
                rcase := 1000 * k + 60 + d;
                bus_write(ClkMem, pbus, SlotI3CxCR, cr_of(q));
                ask_ibi(0, 0 ns, x"6A");
                wait for d * (PERIOD + mem_per) / 4;
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, rdw);
                refused := rdw(SrBitBUSY) = '1';
                if not refused then
                    bus_write(ClkMem, pbus, SlotI3CxCMD, cmd_of(q));
                    bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, rdw);
                    check(rdw(SrBitBUSY) = '1', "I3CBUSY reads 1 right after an accepted launch");
                end if;
                await_idle(rdw);
                check(
                    (rdw(SrBitTCIF) = '0') = refused,
                    "a launch beside an IBI runs, I3CxSR = " & hex(rdw));
                release_targets;
                bus_write(ClkMem, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                wait_falling(clk, 100);
            end loop;
        end procedure;

        -- Clears around the TC flag: a later flag is kept, a readable one is cleared
        procedure check_tc_clear(
            k   : natural;
            q   : i3c_txn_t;
            len : out time) is
            variable rdw     : std_logic_vector(31 downto 0);
            variable t_clear : time;
        begin
            for d in -13 to 12 loop
                rcase := 1000 * k + 100 + d;
                bus_write(ClkMem, pbus, SlotI3CxCMD, cmd_of(q));
                -- The first run measures the frame
                if d > -13 then
                    wait for len + d * maximum(PERIOD, mem_per) / 3;
                    bus_write(ClkMem, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                end if;
                t_clear := now - mem_per / 2;
                wait for 20 * mem_per + 200 * PERIOD;
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, rdw);
                if d = -13 then
                    len := maximum(busy_fall - 5 * PERIOD - t_clear, 5 * maximum(PERIOD, mem_per));
                elsif busy_fall - 5 * PERIOD > t_clear then
                    check(rdw(SrBitTCIF) = '1', "an I3CTCIF after the clear is kept");
                elsif busy_fall < t_clear - 4 * mem_per then
                    check(rdw(SrBitTCIF) = '0', "I3CTCIF is cleared");
                end if;
            end loop;
        end procedure;

        -- Stops SMCLK around the end: the TC flag comes once, and not after BUSY
        procedure check_clock_stop(
            k   : natural;
            q   : i3c_txn_t;
            len : time) is
            variable stop_sr  : std_logic_vector(31 downto 0);
            variable final_sr : std_logic_vector(31 downto 0);
        begin
            for d in -4 to 12 loop
                rcase := 1000 * k + 130 + d;
                bus_write(ClkMem, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                bus_write(ClkMem, pbus, SlotI3CxCMD, cmd_of(q));
                wait for len + d * PERIOD;
                wait until clk = '1';
                clk_on <= false;
                wait for 5 * mem_per;
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, stop_sr);
                check(stop_sr(SrBitBUSY) = '1' or stop_sr(SrBitTCIF) = '1', "I3CTCIF is late when SMCLK stops");
                bus_write(ClkMem, pbus, SlotI3CxSR, stop_sr);
                clk_on <= true;
                wait for 20 * mem_per + 200 * PERIOD;
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, final_sr);
                check((stop_sr(SrBitTCIF) xor final_sr(SrBitTCIF)) = '1', "I3CTCIF comes once around the stop");
            end loop;
        end procedure;

        -- Group 27: register clock from 8 times faster to 64 times slower than the serial clock
        procedure test_clock_ratios is
            variable q   : i3c_txn_t := TXN0;
            variable len : time;
        begin
            report "=== GROUP 27: MCLK from 8 times faster to 64 times slower than SMCLK ===";
            q.n := 0;
            for k in 0 to 9 loop
                -- Never a whole clock ratio, so the phases drift
                mem_per <= (PERIOD / 8) * 2 ** k + 200 ps;
                wait_falling(clk, 200);
                check_table_writes(k);
                check_table_results(k);
                check_transfers(k);
                check_ibis(k);
                check_launches(k, q);
                check_tc_clear(k, q, len);
                check_clock_stop(k, q, len);
                bus_write(ClkMem, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                wait_falling(clk, 100);
            end loop;
            mem_per <= 0 ns;
            wait_falling(clk, 200);
        end procedure;

        -- Both devices raise IBIs during software launches; hold is the longest time an IBI flag is left set
        procedure two_devices(
            t        : i3c_txn_t;
            na       : natural;
            nb       : natural;
            launches : natural;
            hold     : time) is
            variable d        : std_logic_vector(31 downto 0);
            variable snap     : std_logic_vector(31 downto 0);
            variable goal     : nat2_t := (
                dev_req(0) + na,
                dev_req(1) + nb
            );
            variable taken    : nat2_t := dev_served;
            variable left     : natural := launches;
            variable running  : boolean := false;
            variable t_launch : time;
            variable full     : std_logic_vector(31 downto 0);
            variable mdb      : std_logic_vector(7 downto 0);
            variable limit    : natural;
        begin
            limit   := cyc + 4000 * slow(t) * (na + nb + launches + 1);
            dev_req <= goal;
            loop
                bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, d);
                if running and d(SrBitTCIF) = '1' then
                    bus_write(ClkMem, pbus, SlotI3CxSR, sr_mask(SrBitTCIF));
                    running := false;
                    left    := left - 1;
                    -- One IBI frame may be in the way, never two
                    check(
                        tc_rose - t_launch < (130 * slow(t) + 14) * PERIOD + 14 * mem_per,
                        "a launch waits for one IBI at most, not " & time'image(tc_rose - t_launch));
                    if tc_rose - t_launch > worst then
                        worst := tc_rose - t_launch;
                    end if;
                end if;
                check(d(SrBitARBLOST) = '0' and d(SrBitANACK) = '0', "every launch reaches its target");
                if d(SrBitIBIP) = '1' and (hold > 0 ns or left = 0) then
                    bus_read(ClkMem, pbus, rdata_out, SlotI3CxIBI, snap);
                    wait for real(rand.int(0, 1000)) / 1000.0 * hold;
                    full := x"00000000";
                    for i in 0 to 1 loop
                        if snap(6 downto 0) = std_logic_vector(to_unsigned(8 + 4 * i, 7)) then
                            full := x"000200" & '1' & snap(6 downto 0);
                            if i = 0 or b_data then
                                mdb  := std_logic_vector(to_unsigned((128 * i + taken(i)) mod 256, 8));
                                full := i3c_ibi_word(snap(6 downto 0), mdb);
                            end if;
                            taken(i) := taken(i) + 1;
                        end if;
                    end loop;
                    check(snap = full, "every accepted IBI is read, in order: got " & hex(snap) & " want " & hex(full));
                    bus_read(ClkMem, pbus, rdata_out, SlotI3CxIBI, full);
                    check(
                        snap = full,
                        "the snapshot keeps still while I3CIBIP is set, " & hex(snap) & " to " & hex(full));
                    bus_write(ClkMem, pbus, SlotI3CxSR, sr_mask(SrBitIBIP));
                end if;
                -- A launch is refused until the STOP of the last one is over
                if left > 0 and not running and rand.int(0, 7) = 0
                   and now - tc_rose > (10 * slow(t) + 6) * PERIOD + 6 * mem_per then
                    bus_write(ClkMem, pbus, SlotI3CxCMD, cmd_of(t));
                    t_launch := now;
                    running  := true;
                end if;
                exit when (taken = goal and left = 0) or cyc > limit or sb.errors > 20;
            end loop;
            check(taken = goal and left = 0, "every IBI and every launch is done");
            wait_falling(clk, 100 * slow(t));
            check(dev_served = dev_req, "an IBI is accepted once");
            bus_read(ClkMem, pbus, rdata_out, SlotI3CxSR, d);
            check(d = x"00000000", "nothing is left, I3CxSR = " & hex(d));
        end procedure;

        -- Group 28: two devices with IBIs beside software launches
        procedure test_two_devices is
            variable q    : i3c_txn_t;
            variable info : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 28: two devices with IBIs, seed " & integer'image(STRESS_SEED) & " ===";
            -- Assign both devices their addresses
            rcase    := 0;
            b_enable <= true;
            b_pid    <= x"B0000000000B";
            forget_targets;
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0001000"));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(1, '0', "0001100"));
            run_txn(entdaa_txn);
            check(
                a_daa_dynaddr = "0001000" and b_daa_dynaddr = "0001100" and b_daa_assigned = '1',
                "both devices have an address");
            dev_on <= true;

            q   := write_txn(0, "0000100");
            q.n := 0;
            set_target(q.addr, seed => x"00");
            for it in 1 to 60 loop
                rcase := it;
                q.od  := (rand.int(0, 1) + rand.int(0, 1)) * rand.int(0, 6);
                if rand.int(0, 7) = 0 then
                    q.od := rand.int(20, 40);
                end if;
                q.pp    := q.od;
                mem_per <= 0 ns;
                wait_falling(clk, 200);
                if rand.int(0, 2) > 0 then
                    mem_per <= (PERIOD / 8) * 2 ** rand.int(0, 6) + 200 ps;
                end if;
                for i in 0 to 1 loop
                    dev_gap(i) <= T_AVAL + rand.int(0, 1) * rand.int(0, 3000) * 1 ns;
                end loop;
                b_data <= rand.int(0, 1) = 1;
                wait_falling(clk, 200);
                bus_write(ClkMem, pbus, SlotI3CxCR, cr_of(q));
                bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '1', "0001000", '1'));
                bus_write(ClkMem, pbus, SlotI3CxDATINFO, x"2204A000");
                bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(1, '1', "0001100", '1'));
                info := INFO_B when b_data else x"4400B000";
                bus_write(ClkMem, pbus, SlotI3CxDATINFO, info);
                bus_write(ClkMem, pbus, SlotI3CxSR, SR_ALL_FLAGS);
                two_devices(
                    q,
                    rand.int(0, 4),
                    rand.int(0, 4),
                    rand.int(0, 4),
                    rand.int(0, 1) * rand.int(1, 200) * slow(q) * PERIOD);
                exit when sb.errors > 20;
            end loop;
            check(
                dev_refused(0) > 20 and dev_refused(1) > 20,
                "both devices were refused, "
                    & integer'image(dev_refused(0)) & " and " & integer'image(dev_refused(1)) & " times");
            report "GROUP 28: served " & integer'image(dev_served(0)) & "+" & integer'image(dev_served(1))
                & ", refused " & integer'image(dev_refused(0)) & "+" & integer'image(dev_refused(1))
                & ", longest launch " & time'image(worst);
            mem_per <= 0 ns;
            dev_on  <= false;
            wait_falling(clk, 200);
        end procedure;

        -- Fills the device table: device A in entry 0, device B in entry 1, the rest empty
        procedure list_devices(
            a_valid : std_logic;
            a_data  : std_logic;
            b_valid : std_logic) is
        begin
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, a_valid, "0001000", a_valid));
            bus_write(clk, pbus, SlotI3CxDATINFO, x"220" & '0' & a_data & "00" & x"A000");
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(1, b_valid, "0001100", b_valid));
            bus_write(clk, pbus, SlotI3CxDATINFO, INFO_B);
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(2, '0'));
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(3, '0'));
        end procedure;

        -- A private write that must work at the first try
        procedure write_once(t : i3c_txn_t) is
        begin
            tx_b(0) := rbyte;
            set_target(t.addr, seed => x"00");
            run_txn(t);
            grade(t, 1, true);
            bus_write(clk, pbus, SlotI3CxSR, x"000001FE");
        end procedure;

        -- Raises one IBI on device A and checks all that an accepted or refused one shows
        procedure try_ibi(
            t      : i3c_txn_t;
            data   : boolean;
            mdb    : std_logic_vector(7 downto 0);
            listed : boolean) is
            variable d      : std_logic_vector(31 downto 0);
            variable want   : std_logic_vector(31 downto 0) := x"00000000";
            variable before : natural;
            variable rises  : natural := 10;
        begin
            if listed then
                want := x"00020088";
                if data then
                    want  := i3c_ibi_word("0001000", mdb);
                    rises := 19;
                end if;
            end if;
            bus_write(clk, pbus, SlotI3CxCR, cr_of(t));
            before         := a_obs_ibi_count;
            a_ibi_has_data <= data;
            ask_ibi(0, 0 ns, mdb);
            for i in 1 to 2000 + 200 * slow(t) loop
                wait_falling(clk, 1);
                exit when a_obs_ibi_count /= before;
            end loop;
            check(a_obs_ibi_count = before + 1, "the IBI frame ends with a STOP");
            wait_falling(clk, 8 * slow(t) + 20);
            check((a_obs_ibi_acked = '1') = listed, "the table decides the ACK");
            check(
                f_rises = rises,
                "the IBI frame has " & integer'image(f_rises) & " SCL cycles, not " & integer'image(rises));
            check(sda_x = '1' and scl_x = '1' and not in_frame, "the bus is free after the IBI");
            bus_read(clk, pbus, rdata_out, SlotI3CxSR, d);
            check(
                (d = sr_mask(SrBitIBIP)) = listed and (d = x"00000000") = not listed,
                "the flags after the IBI, I3CxSR = " & hex(d));
            check((irq_ibi = '1') = listed, "the interrupt follows the ACK");
            bus_read(clk, pbus, rdata_out, SlotI3CxIBI, d);
            check(d = want, "I3CxIBI after the IBI, got " & hex(d) & " want " & hex(want));
            bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitIBIP));
        end procedure;

        -- Checks the IBI of one device from the flag to the ACK
        procedure expect_served(
            t   : i3c_txn_t;
            dev : natural;
            mdb : std_logic_vector(7 downto 0);
            who : string) is
            variable d    : std_logic_vector(31 downto 0);
            variable want : std_logic_vector(31 downto 0);
        begin
            want := i3c_ibi_word(std_logic_vector(to_unsigned(8 + 4 * dev, 7)), mdb);
            await_flag(SrBitIBIP, "I3CIBIP of the " & who & " device");
            bus_read(clk, pbus, rdata_out, SlotI3CxIBI, d);
            check(d = want, "the " & who & " device is served, got " & hex(d));
            wait_falling(clk, 10 * slow(t) + 200);
            check(dev_served(dev) = dev_req(dev), "the " & who & " device sees its ACK");
            bus_write(clk, pbus, SlotI3CxSR, sr_mask(SrBitIBIP));
        end procedure;

        -- Listed and unlisted devices with one divider
        procedure check_listing(
            k : natural;
            q : i3c_txn_t) is
            variable mdb : std_logic_vector(7 downto 0);
        begin
            -- Listed, with and without a data byte
            rcase := 1000 * k;
            list_devices('1', '1', '1');
            try_ibi(q, true, x"5C", true);
            write_once(q);
            try_ibi(q, true, x"DC", true);
            write_once(q);
            list_devices('1', '0', '1');
            try_ibi(q, false, x"00", true);
            write_once(q);
            -- Refused: another device listed, an empty table, or an address not marked valid
            for table in 0 to 2 loop
                for kind in 0 to 2 loop
                    rcase := 1000 * k + 100 + 10 * table + kind;
                    list_devices('0', to_sl(table /= 1), to_sl(table /= 1));
                    if table = 2 then
                        bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '1', "0001000", '0', "0001000", '1'));
                    else
                        bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0'));
                    end if;
                    if table = 1 then
                        bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(1, '0'));
                    end if;
                    mdb := x"DC" when kind = 2 else x"5C";
                    try_ibi(q, kind > 0, mdb, false);
                    write_once(q);
                    -- A listed device is served right after a refused one
                    if table = 0 then
                        try_ibi(q, kind > 0, mdb, false);
                        dev_req(1) <= dev_req(1) + 1;
                        expect_served(q, 1, dev_mdb(1), "listed");
                    end if;
                end loop;
            end loop;
            -- An entry with only its address marked valid is enough
            rcase := 1000 * k + 200;
            list_devices('1', '1', '1');
            bus_write(ClkMem, pbus, SlotI3CxDAT, i3c_mk_dat(0, '0', "0001000", '1'));
            try_ibi(q, true, x"5C", true);
            write_once(q);
        end procedure;

        -- An unlisted device repeats its IBI, beside writes that must all work
        procedure check_retries(k : natural) is
            variable q       : i3c_txn_t;
            variable mdb     : std_logic_vector(7 downto 0);
            variable refused : natural;
        begin
            rcase := 9000 + k;
            q     := write_txn(DIVS_A(k), "0000100");
            list_devices('0', '1', '1');
            bus_write(clk, pbus, SlotI3CxCR, cr_of(q));
            a_ibi_has_data <= true;
            dev_unlisted   <= true;
            dev_on         <= true;
            refused        := dev_refused(0);
            dev_req(0)     <= dev_req(0) + 1;
            for i in 1 to 20 loop
                wait_falling(clk, rand.int(0, 200 * slow(q)));
                write_once(q);
                check(flags(SrBitIBIP) = '0', "a refused IBI sets no flag");
            end loop;
            wait_falling(clk, 400 * slow(q));
            check(
                dev_refused(0) >= refused + 5,
                "the device is refused again and again, " & integer'image(dev_refused(0) - refused) & " times");
            check(dev_served(0) /= dev_req(0), "the device is still waiting");
            -- Once listed, it is served
            mdb := dev_mdb(0);
            list_devices('1', '1', '1');
            expect_served(q, 0, mdb, "waiting");
            dev_on       <= false;
            dev_unlisted <= false;
            wait_falling(clk, 10);
        end procedure;

        -- Group 29: the device table decides who may interrupt
        procedure test_device_table is
        begin
            report "=== GROUP 29: the device table decides who may interrupt, seed "
                & integer'image(STRESS_SEED) & " ===";
            b_data <= true;
            release_targets;
            for k in 0 to 4 loop
                check_listing(k, write_txn(DIVS_A(k)));
            end loop;
            for k in 0 to 2 loop
                check_retries(k);
            end loop;
        end procedure;

        -- Group 11: a wrong expected byte that must fail
        procedure negative_control is
        begin
            report "=== GROUP 11: NEGATIVE CONTROL (stage 3) ===";
            sb.check_slv(
                "NEGATIVE CONTROL: wrong expected IBI MDB (must FAIL)",
                neg_ibi_mdb,
                std_logic_vector(unsigned(neg_ibi_mdb) + 1));
        end procedure;

    begin
        -- === Tests ===
        reset_pulse(resetn, PERIOD, 4, 4);

        -- The groups inherit state, so their order matters
        test_reset_values;
        test_registers;
        test_write;
        test_read;
        test_multi_byte;
        test_short_read;
        test_nack;
        test_legacy;
        test_parity;
        test_bit_rate;
        test_launch_guards;
        test_interrupts;
        test_entdaa;
        test_assigned_write;
        test_setdasa;
        test_daadone;
        test_ibi;
        test_refused_ibi;
        test_ibi_phases;
        test_daa_ends;

        -- Random groups start with target A alone on the bus
        rand.seed(STRESS_SEED, STRESS_SEED * 7919 + 13);
        a_ibi_has_data <= true;
        tx_b := (others => x"00");
        assign_a;
        test_dividers;
        test_ibi_at_launch;
        test_ibi_at_bus_free;
        test_sda_low;
        test_lost_transfers;
        test_entdaa_sizes;
        test_writes_in_frame;
        test_random;
        test_launch_at_end;
        test_ibi_clear;
        test_clock_ratios;
        test_two_devices;
        test_device_table;

        -- Verdict: exactly one error, from the negative control
        negative_control;
        wait for 1 us;
        sb.finish("I3C_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
