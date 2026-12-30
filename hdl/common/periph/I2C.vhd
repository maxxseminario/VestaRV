-- VestaRV: I2C controller
-- Combined master and slave on open-drain pads, one interrupt line per event. EnMemPeriph and WEn are active-low.
-- The slave is oversampled on smclk behind a synchronizer and spike filter, so SDA and SCL never clock a flop.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.Constants.all;
use work.i2c_regs_pkg.all;

entity I2C is
    generic (
        -- Reset value of the slave address
        default_SAD : std_logic_vector(6 downto 0) := (others => '0');

        -- Clock rates for the oversampling check
        PCLK_HZ     : natural := 24000000;
        SCL_MAX_HZ  : natural := 400000
    );
    port (
        -- Clock and reset
        smclk       : in  std_logic;
        resetn      : in  std_logic;

        -- Interrupts
        irq_str     : out std_logic;
        irq_spr     : out std_logic;
        irq_msts    : out std_logic;
        irq_msps    : out std_logic;
        irq_marb    : out std_logic;
        irq_mtxe    : out std_logic;
        irq_mnr     : out std_logic;
        irq_mxc     : out std_logic;
        irq_sa      : out std_logic;
        irq_stxe    : out std_logic;
        irq_sovf    : out std_logic;
        irq_snr     : out std_logic;
        irq_sxc     : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- SDA pin
        SDA_IN      : in  std_logic;
        SDA_OUT     : out std_logic;
        SDA_DIR     : out std_logic;
        SDA_REN_in  : in  std_logic;
        SDA_REN     : out std_logic;

        -- SCL pin
        SCL_IN      : in  std_logic;
        SCL_OUT     : out std_logic;
        SCL_DIR     : out std_logic;
        SCL_REN_in  : in  std_logic;
        SCL_REN     : out sl
    );
end I2C;

architecture behavioral of I2C is

    -- === Constants and types ===
    -- Lowest clock ratio that the slave can follow
    constant MIN_PCLK_PER_SCL : natural := 32;

    -- Puts the slave address generic into the reset values
    constant RSTVAL_OR_I2C : reg_arr_t := (
        RegSlotI2CxAR => pad(default_SAD),
        others        => (others => '0')
    );

    -- Master states
    type MasterState_t is (
        MasterStateStart1,
        MasterStateStart2,
        MasterStateDataTransmitter1,
        MasterStateDataTransmitter2,
        MasterStateDataTransmitter3,
        MasterStateDataTransmitter4,
        MasterStateAckTransmitter1,
        MasterStateAckTransmitter2,
        MasterStateAckTransmitter3,
        MasterStateAckTransmitter4,
        MasterStateDataReceiver1,
        MasterStateDataReceiver2,
        MasterStateDataReceiver3,
        MasterStateDataReceiver4,
        MasterStateAckReceiver1,
        MasterStateAckReceiver2,
        MasterStateAckReceiver3,
        MasterStateAckReceiver4,
        MasterStateStop1,
        MasterStateStop2,
        MasterStateStop3
    );

    -- Slave states
    type SlaveState_t is (
        SlaveStateAddr,
        SlaveStateAck,
        SlaveStateReceiver,
        SlaveStateTransmitter,
        SlaveStateNotAddressed
    );

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal wrh_s   : std_logic_vector(0 to NWORDS-1);
    signal wr_inh  : std_logic_vector(0 to NWORDS-1);
    signal fcr_wr  : std_logic;
    signal mtx_wr  : std_logic;

    -- Registers, events and flags
    signal I2CxCR      : std_logic_vector(21 downto 0);
    signal I2CxSR      : std_logic_vector(15 downto 0);
    signal sr_clr      : std_logic_vector(15 downto 0);
    signal level_d     : std_logic_vector(2 downto 0);
    signal level_q     : std_logic_vector(2 downto 0);
    signal evt_tgl     : std_logic_vector(I2CMSPS_LSB downto I2CMXC_LSB);
    signal evt_tgl_d   : std_logic_vector(I2CMSPS_LSB downto I2CMXC_LSB);
    signal bus_evt     : std_logic_vector(I2CMSTS_LSB downto I2CSPR_LSB);
    signal bus_clr     : std_logic_vector(I2CMSTS_LSB downto I2CSPR_LSB);
    signal bus_new     : std_logic_vector(I2CMSTS_LSB downto I2CSPR_LSB);
    signal bus_flags   : std_logic_vector(I2CMSTS_LSB downto I2CSPR_LSB);
    signal slv_evt     : std_logic_vector(I2CSA_LSB downto I2CSTXE_LSB);
    signal slv_new     : std_logic_vector(I2CSA_LSB downto I2CSTXE_LSB);
    signal slv_flags   : std_logic_vector(I2CSA_LSB downto I2CSTXE_LSB);
    signal start2      : std_logic;
    signal start2_d    : std_logic;
    signal sja_d       : std_logic;
    signal mcb_d       : std_logic;
    signal snr_q       : std_logic;
    signal snr_rd      : std_logic;
    signal I2CxMTX     : std_logic_vector(7 downto 0);
    signal I2CxMRX     : std_logic_vector(7 downto 0);
    signal I2CxMRX_mem : std_logic_vector(7 downto 0);
    signal I2CxSTX     : std_logic_vector(7 downto 0);
    signal I2CxSRX     : std_logic_vector(7 downto 0);
    signal I2CxSRX_mem : std_logic_vector(7 downto 0);
    signal I2CxAR      : std_logic_vector(6 downto 0);
    signal I2CxAMR     : std_logic_vector(6 downto 0);

    -- Slave byte toggles for the register clock
    signal srx_tgl      : std_logic;
    signal sxc_tgl      : std_logic;
    signal srx_tgl_prev : std_logic;
    signal sxc_tgl_prev : std_logic_vector(1 downto 0);
    signal rx_tgl_d     : std_logic_vector(1 downto 0);
    signal rx_tgl_q     : std_logic_vector(1 downto 0);

    -- Control bits, commands and status
    signal I2CMDIV   : std_logic_vector(3 downto 0);
    signal I2CGCE    : std_logic;
    signal I2CSN     : std_logic;
    signal I2CSCS    : std_logic;
    signal I2CSEN    : std_logic;
    signal I2CMEN    : std_logic;
    signal I2CSC     : std_logic;
    signal I2CMRB    : std_logic;
    signal I2CMSP    : std_logic;
    signal I2CMST    : std_logic;
    signal I2CSXC    : std_logic;
    signal I2CSNR    : std_logic;
    signal I2CSOVF   : std_logic;
    signal sxc_seen  : std_logic;
    signal sovf_seen : std_logic;
    signal sxc_clr   : std_logic;
    signal sovf_clr  : std_logic;
    signal I2CSTM    : std_logic;
    signal I2CMCB    : std_logic;
    signal I2CBS     : std_logic;

    -- Handshake between the commands and the state machines
    signal cmd_sync_d        : std_logic_vector(3 downto 0);
    signal cmd_sync_q        : std_logic_vector(3 downto 0);
    signal I2CMST_s          : std_logic;
    signal I2CMSP_s          : std_logic;
    signal I2CMRB_s          : std_logic;
    signal MasterWrite_s     : std_logic;
    signal ClearI2CMST       : std_logic;
    signal ClearI2CMSP       : std_logic;
    signal ClearI2CMRB       : std_logic;
    signal MasterWrite       : std_logic;
    signal ClearMasterWrite  : std_logic;
    signal StartSlaveRX      : std_logic;
    signal ClearStartSlaveRX : std_logic;

    -- Master
    signal ClkMaster   : std_logic;
    signal EnClkMaster : std_logic;
    signal MasterSDA   : std_logic;
    signal MasterSCL   : std_logic;
    signal SclHeld     : std_logic;
    signal MasterState : MasterState_t;
    signal MasterBit   : std_logic_vector(2 downto 0);
    signal MasterData  : std_logic_vector(7 downto 0);

    -- Slave
    signal SlaveSDA           : std_logic;
    signal SlaveFsmSDA        : std_logic;
    signal SlaveSCL           : std_logic;
    signal SDA_LAT            : std_logic;
    signal SlaveJustAddressed : std_logic;
    signal ClearI2CSC         : std_logic;
    signal SlaveState         : SlaveState_t;
    signal SlaveBit           : std_logic_vector(2 downto 0);
    signal SlaveData          : std_logic_vector(7 downto 0);

    -- Synchronized and filtered pins
    signal pin_sync_d : std_logic_vector(1 downto 0);
    signal pin_sync_q : std_logic_vector(1 downto 0);
    signal sda_s      : std_logic;
    signal sda_h1     : std_logic;
    signal sda_h2     : std_logic;
    signal sda_f      : std_logic;
    signal sda_fd     : std_logic;
    signal scl_s      : std_logic;
    signal scl_h1     : std_logic;
    signal scl_h2     : std_logic;
    signal scl_f      : std_logic;
    signal scl_fd     : std_logic;
    signal scl_rise   : std_logic;
    signal scl_fall   : std_logic;
    signal start_det  : std_logic;
    signal stop_det   : std_logic;
    signal bus_off    : std_logic;

begin

    -- The clock must be fast enough to oversample the bus
    assert PCLK_HZ >= MIN_PCLK_PER_SCL * SCL_MAX_HZ
        report "I2C: peripheral clock " & integer'image(PCLK_HZ)
               & " Hz is below the " & integer'image(MIN_PCLK_PER_SCL)
               & "x minimum for SCL_MAX_HZ " & integer'image(SCL_MAX_HZ)
               & " Hz; the oversampled slave cannot follow that bus."
        severity failure;

    -- === Register fields, pins and interrupts ===
    -- Register values
    I2CxCR  <= regs_q(RegSlotI2CxCR)(I2CxCR'range);
    I2CxMTX <= regs_q(RegSlotI2CxMTX)(I2CxMTX'range);
    I2CxSTX <= regs_q(RegSlotI2CxSTX)(I2CxSTX'range);
    I2CxAR  <= regs_q(RegSlotI2CxAR)(I2CxAR'range);
    I2CxAMR <= regs_q(RegSlotI2CxAMR)(I2CxAMR'range);

    -- Control bits
    I2CMDIV <= I2CxCR(I2CMDIV_MSB downto I2CMDIV_LSB);
    I2CGCE  <= I2CxCR(I2CGCE_LSB);
    I2CSCS  <= I2CxCR(I2CSCS_LSB);
    I2CSN   <= I2CxCR(I2CSN_LSB);
    I2CSEN  <= I2CxCR(I2CSEN_LSB);
    I2CMEN  <= I2CxCR(I2CMEN_LSB);

    -- Status register
    I2CxSR <= level_q & slv_flags & I2CSOVF & snr_rd & I2CSXC &
              bus_flags(I2CMSTS_LSB downto I2CMXC_LSB) &
              (bus_flags(I2CSTR_LSB downto I2CSPR_LSB) and (1 downto 0 => I2CMEN or I2CSEN));

    -- Slave acknowledge bit, shown together with its event
    snr_rd <= I2CSNR when slv_new(I2CSTXE_LSB) = '1' else snr_q;

    -- Open-drain pins, driven by the master while it owns the bus
    SDA_OUT <= '0';
    SCL_OUT <= '0';
    SDA_REN <= SDA_REN_in;
    SCL_REN <= SCL_REN_in;
    SDA_DIR <= not MasterSDA when I2CMCB = '1' else not SlaveSDA;
    SCL_DIR <= not MasterSCL when I2CMCB = '1' else not SlaveSCL;

    -- Interrupts
    irq_str  <= I2CxSR(I2CSTR_LSB)  and I2CxCR(I2CSTRIE_LSB);
    irq_spr  <= I2CxSR(I2CSPR_LSB)  and I2CxCR(I2CSPRIE_LSB);
    irq_msts <= I2CxSR(I2CMSTS_LSB) and I2CxCR(I2CMSTSIE_LSB);
    irq_msps <= I2CxSR(I2CMSPS_LSB) and I2CxCR(I2CMSPSIE_LSB);
    irq_marb <= I2CxSR(I2CMARB_LSB) and I2CxCR(I2CMARBIE_LSB);
    irq_mtxe <= I2CxSR(I2CMTXE_LSB) and I2CxCR(I2CMTXEIE_LSB);
    irq_mnr  <= I2CxSR(I2CMNR_LSB)  and I2CxCR(I2CMNRIE_LSB);
    irq_mxc  <= I2CxSR(I2CMXC_LSB)  and I2CxCR(I2CMXCIE_LSB);
    irq_sa   <= I2CxSR(I2CSA_LSB)   and I2CxCR(I2CSAIE_LSB);
    irq_stxe <= I2CxSR(I2CSTXE_LSB) and I2CxCR(I2CSTXEIE_LSB);
    irq_sovf <= I2CxSR(I2CSOVF_LSB) and I2CxCR(I2CSOVFIE_LSB);
    irq_snr  <= I2CxSR(I2CSNR_LSB)  and I2CxCR(I2CSNRIE_LSB);
    irq_sxc  <= I2CxSR(I2CSXC_LSB)  and I2CxCR(I2CSXCIE_LSB);

    -- === Pin filter and bus state ===
    -- Synchronizes the pins
    pin_sync_d <= SDA_IN & SCL_IN;

    u_sync_pins : entity work.sync
        generic map (
            WIDTH   => 2,
            DEPTH   => 2,
            RST_VAL => "11"
        )
        port map (
            clk    => smclk,
            areset => resetn,
            d      => pin_sync_d,
            q      => pin_sync_q
        );

    sda_s <= pin_sync_q(1);
    scl_s <= pin_sync_q(0);

    -- Removes short spikes
    pin_filter_proc: process(smclk, resetn)
    begin
        if resetn = '0' then
            sda_h1 <= '1';
            sda_h2 <= '1';
            sda_f  <= '1';
            sda_fd <= '1';
            scl_h1 <= '1';
            scl_h2 <= '1';
            scl_f  <= '1';
            scl_fd <= '1';
        elsif rising_edge(smclk) then
            sda_h1 <= sda_s;
            sda_h2 <= sda_h1;
            scl_h1 <= scl_s;
            scl_h2 <= scl_h1;
            if sda_s = sda_h1 and sda_h1 = sda_h2 then
                sda_f <= sda_s;
            end if;
            if scl_s = scl_h1 and scl_h1 = scl_h2 then
                scl_f <= scl_s;
            end if;
            sda_fd <= sda_f;
            scl_fd <= scl_f;
        end if;
    end process;

    -- Clock edges, START and STOP
    scl_rise  <= scl_f and not scl_fd;
    scl_fall  <= not scl_f and scl_fd;
    start_det <= not sda_f and sda_fd and scl_f and scl_fd;
    stop_det  <= sda_f and not sda_fd and scl_f and scl_fd;

    -- Holds the bus state clear while both enables are off
    -- The clears are asynchronous, so only a flop may drive them: one write can swap the enables.
    bus_off_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            bus_off <= '1';
        elsif rising_edge(ClkMem) then
            bus_off <= I2CMEN nor I2CSEN;
        end if;
    end process;

    -- Marks a START until SCL next falls
    start_mark_proc: process(
        resetn,
        bus_off,
        ClearStartSlaveRX,
        smclk)
    begin
        if resetn = '0' or bus_off = '1' or ClearStartSlaveRX = '1' then
            StartSlaveRX <= '0';
        elsif rising_edge(smclk) then
            if start_det = '1' then
                StartSlaveRX <= '1';
            end if;
        end if;
    end process;

    -- Ends the START mark
    start_clear_proc: process(
        resetn,
        bus_off,
        smclk)
    begin
        if resetn = '0' or bus_off = '1' then
            ClearStartSlaveRX <= '0';
        elsif rising_edge(smclk) then
            if scl_fall = '1' then
                ClearStartSlaveRX <= StartSlaveRX;
            end if;
        end if;
    end process;

    -- Bus busy from START to STOP
    bus_busy_proc: process(
        resetn,
        bus_off,
        StartSlaveRX,
        smclk)
    begin
        if resetn = '0' or bus_off = '1' then
            I2CBS <= '0';
        elsif StartSlaveRX = '1' then
            I2CBS <= '1';
        elsif rising_edge(smclk) then
            if stop_det = '1' then
                I2CBS <= '0';
            end if;
        end if;
    end process;

    -- === Master ===
    -- Runs the master clock only while it is needed
    EnClkMaster <= I2CMST or ClearI2CMST or I2CMCB;

    -- Divides the clock for the master, which steps half a clock away from the pins and flags that it reads
    CGMaster: entity work.ClkDivPower2
        generic map (nbits => 4)
        port map (
            resetn => resetn,
            En     => EnClkMaster,
            ClkIn  => not smclk,
            DivSel => I2CMDIV,
            ClkOut => ClkMaster
        );

    -- Commands into the master clock domain
    -- I2CMST also starts that clock, and its first pulse may be too short for some flops.
    cmd_sync_d <= I2CMST & I2CMSP & I2CMRB & MasterWrite;
    u_sync_cmd : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => ClkMaster,
            areset => I2CMEN,
            d      => cmd_sync_d,
            q      => cmd_sync_q
        );
    I2CMST_s      <= cmd_sync_q(3);
    I2CMSP_s      <= cmd_sync_q(2);
    I2CMRB_s      <= cmd_sync_q(1);
    MasterWrite_s <= cmd_sync_q(0);

    -- Master state machine, one step per divided clock
    master_fsm_proc: process(
        resetn,
        I2CMEN,
        ClkMaster)

        -- Signals an event to the flags
        procedure raise(flag : in natural) is
        begin
            evt_tgl(flag) <= not evt_tgl(flag);
        end procedure;

    begin
        if resetn = '0' or I2CMEN = '0' then
            MasterState      <= MasterStateStart1;
            MasterBit        <= (others => '1');
            I2CMCB           <= '0';
            MasterSDA        <= '1';
            MasterSCL        <= '1';
            MasterData       <= (others => '0');
            ClearI2CMST      <= '0';
            ClearI2CMSP      <= '0';
            ClearI2CMRB      <= '0';
            ClearMasterWrite <= '0';
            SclHeld          <= '0';
        elsif rising_edge(ClkMaster) then

            -- A START or STOP waits one more step after a slave has held SCL
            SclHeld <= MasterSCL and not scl_s;

            ClearI2CMST      <= '0';
            ClearI2CMSP      <= '0';
            ClearMasterWrite <= '0';
            ClearI2CMRB      <= '0';

            case MasterState is
                -- START or repeated START
                when MasterStateStart1 =>
                    if I2CMST_s = '1' or ClearI2CMST = '1' or I2CMCB = '1' then
                        ClearI2CMST <= '1';
                        MasterBit   <= "111";
                        MasterSCL   <= '1';
                        if (I2CMCB = '1' or I2CBS = '0') and MasterSCL = '1' and scl_s = '1' and SclHeld = '0' then
                            I2CMCB      <= '1';
                            MasterSDA   <= '0';
                            MasterState <= MasterStateStart2;
                        end if;
                    end if;
                when MasterStateStart2 =>
                    MasterSCL <= '0';
                    if MasterWrite_s = '1' then
                        ClearMasterWrite <= '1';
                        MasterData       <= I2CxMTX;
                        MasterState      <= MasterStateDataTransmitter1;
                    end if;

                -- Send a byte and check for lost arbitration
                when MasterStateDataTransmitter1 =>
                    MasterSDA  <= MasterData(7);
                    MasterData <= MasterData(6 downto 0) & '1';
                    if ClearMasterWrite = '1' then
                        raise(I2CMTXE_LSB);
                    end if;
                    MasterState <= MasterStateDataTransmitter2;
                when MasterStateDataTransmitter2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateDataTransmitter3;
                when MasterStateDataTransmitter3 =>
                    if scl_s = '1' then
                        if sda_s /= MasterSDA then
                            raise(I2CMARB_LSB);
                            MasterSDA   <= '1';
                            MasterState <= MasterStateStop1;
                        else
                            MasterState <= MasterStateDataTransmitter4;
                        end if;
                    end if;
                when MasterStateDataTransmitter4 =>
                    MasterSCL <= '0';
                    MasterBit <= std_logic_vector(unsigned(MasterBit) - 1);
                    if MasterBit = "000" then
                        MasterState <= MasterStateAckTransmitter1;
                    else
                        MasterState <= MasterStateDataTransmitter1;
                    end if;

                -- Read the acknowledge bit, then wait for the next command
                when MasterStateAckTransmitter1 =>
                    MasterSDA   <= '1';
                    MasterState <= MasterStateAckTransmitter2;
                when MasterStateAckTransmitter2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateAckTransmitter3;
                when MasterStateAckTransmitter3 =>
                    if scl_s = '1' then
                        if sda_s = '1' then
                            raise(I2CMNR_LSB);
                        end if;
                        MasterState <= MasterStateAckTransmitter4;
                    end if;
                when MasterStateAckTransmitter4 =>
                    MasterSCL <= '0';
                    if MasterSCL = '1' then
                        raise(I2CMXC_LSB);
                    end if;
                    if I2CMSP_s = '1' then
                        MasterState <= MasterStateStop1;
                    elsif I2CMST_s = '1' then
                        MasterState <= MasterStateStart1;
                    elsif MasterWrite_s = '1' then
                        ClearMasterWrite <= '1';
                        MasterData       <= I2CxMTX;
                        MasterState      <= MasterStateDataTransmitter1;
                    elsif I2CMRB_s = '1' then
                        MasterState <= MasterStateDataReceiver1;
                    end if;

                -- Receive a byte, then wait for the next command
                when MasterStateDataReceiver1 =>
                    MasterSDA   <= '1';
                    MasterState <= MasterStateDataReceiver2;
                    ClearI2CMRB <= '1';
                when MasterStateDataReceiver2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateDataReceiver3;
                when MasterStateDataReceiver3 =>
                    if scl_s = '1' then
                        MasterData  <= MasterData(6 downto 0) & sda_s;
                        MasterState <= MasterStateDataReceiver4;
                    end if;
                when MasterStateDataReceiver4 =>
                    MasterSCL <= '0';
                    MasterBit <= std_logic_vector(unsigned(MasterBit) - 1);
                    if MasterBit = "000" then
                        if MasterSCL = '1' then
                            raise(I2CMXC_LSB);
                            I2CxMRX <= MasterData;
                        end if;
                        if I2CMRB_s = '1' or I2CMST_s = '1' or I2CMSP_s = '1' then
                            MasterState <= MasterStateAckReceiver1;
                        else
                            MasterBit <= "000";
                        end if;
                    else
                        MasterState <= MasterStateDataReceiver1;
                    end if;

                -- Acknowledge the byte, except before a STOP or repeated START
                when MasterStateAckReceiver1 =>
                    MasterSDA   <= I2CMSP_s or I2CMST_s;
                    MasterState <= MasterStateAckReceiver2;
                when MasterStateAckReceiver2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateAckReceiver3;
                when MasterStateAckReceiver3 =>
                    if scl_s = '1' then
                        MasterState <= MasterStateAckReceiver4;
                    end if;
                when MasterStateAckReceiver4 =>
                    MasterSCL <= '0';
                    if I2CMSP_s = '1' then
                        MasterState <= MasterStateStop1;
                    elsif I2CMST_s = '1' then
                        if MasterSCL = '0' then
                            MasterState <= MasterStateStart1;
                            MasterSCL   <= '1';
                        end if;
                    else
                        MasterState <= MasterStateDataReceiver1;
                    end if;

                -- STOP, or only let go of the bus after lost arbitration
                when MasterStateStop1 =>
                    MasterSDA   <= MasterSCL;
                    MasterState <= MasterStateStop2;
                when MasterStateStop2 =>
                    MasterSCL        <= '1';
                    ClearI2CMST      <= '1';
                    ClearI2CMSP      <= '1';
                    ClearI2CMRB      <= '1';
                    ClearMasterWrite <= '1';
                    MasterState      <= MasterStateStop3;
                when MasterStateStop3 =>
                    if MasterSDA = '1' or (scl_s = '1' and SclHeld = '0') then
                        MasterSDA   <= '1';
                        raise(I2CMSPS_LSB);
                        I2CMCB      <= '0';
                        MasterState <= MasterStateStart1;
                    end if;
            end case;
        end if;

        if resetn = '0' then
            I2CxMRX <= (others => '0');
            evt_tgl <= (others => '0');
        end if;
    end process;

    -- === Slave ===
    -- Samples SDA when SCL rises
    sda_sample_proc: process(
        resetn,
        I2CSEN,
        I2CBS,
        I2CMCB,
        smclk)
    begin
        if resetn = '0' or I2CSEN = '0' or I2CBS = '0' or I2CMCB = '1' then
            SDA_LAT <= '0';
        elsif rising_edge(smclk) then
            if scl_rise = '1' then
                SDA_LAT <= sda_f;
            end if;
        end if;
    end process;

    -- Slave acknowledge and clock stretching
    SlaveSDA <= I2CSN when (SlaveJustAddressed = '1' or I2CSTM = '0') and SlaveState = SlaveStateAck else SlaveFsmSDA;
    SlaveSCL <= '0' when I2CSCS = '1' and I2CSC = '0' and SlaveState = SlaveStateAck else '1';

    -- Slave state machine, steps when SCL falls
    slave_fsm_proc: process(
        resetn,
        I2CSEN,
        I2CBS,
        StartSlaveRX,
        I2CMCB,
        smclk)
    begin
        if resetn = '0' or I2CSEN = '0' or I2CBS = '0' or StartSlaveRX = '1' or I2CMCB = '1' then
            SlaveState         <= SlaveStateAddr;
            SlaveFsmSDA        <= '1';
            SlaveBit           <= "111";
            SlaveJustAddressed <= '0';
            ClearI2CSC         <= '1';
            I2CSTM             <= '0';
        elsif rising_edge(smclk) then
            if scl_fall = '1' then
                SlaveJustAddressed <= '0';
                ClearI2CSC         <= '1';
                SlaveBit           <= std_logic_vector(unsigned(SlaveBit) - 1);
                SlaveData          <= SlaveData(6 downto 0) & SDA_LAT;

                case SlaveState is
                    -- Compare the address, or accept a general call
                    when SlaveStateAddr =>
                        if SlaveBit = "000" then
                            if ((SlaveData(6 downto 0) xnor I2CxAR) or I2CxAMR) = "1111111"
                                or (I2CGCE = '1' and SlaveData(6 downto 0) = "0000000" and SDA_LAT = '0') then
                                I2CxSRX <= SlaveData(6 downto 0) & SDA_LAT;
                                srx_tgl <= not srx_tgl;
                                I2CSTM             <= SDA_LAT;
                                SlaveFsmSDA        <= '1';
                                SlaveJustAddressed <= '1';
                                ClearI2CSC         <= '0';
                                SlaveState         <= SlaveStateAck;
                            else
                                SlaveState <= SlaveStateNotAddressed;
                            end if;
                        end if;

                    -- Acknowledge done, go on to receive or transmit
                    when SlaveStateAck =>
                        SlaveFsmSDA <= '1';
                        if I2CSTM = '1' then
                            I2CSNR      <= SDA_LAT;
                            SlaveData   <= I2CxSTX(6 downto 0) & '0';
                            SlaveFsmSDA <= I2CxSTX(7) or SDA_LAT;
                            SlaveState  <= SlaveStateTransmitter;
                        else
                            SlaveState <= SlaveStateReceiver;
                        end if;
                        SlaveBit <= "111";

                    -- Receive a byte
                    when SlaveStateReceiver =>
                        if SlaveBit = "000" then
                            I2CxSRX <= SlaveData(6 downto 0) & SDA_LAT;
                            srx_tgl <= not srx_tgl;
                            sxc_tgl     <= not sxc_tgl;
                            SlaveFsmSDA <= '1';
                            ClearI2CSC  <= '0';
                            SlaveState  <= SlaveStateAck;
                        end if;

                    -- Send a byte
                    when SlaveStateTransmitter =>
                        SlaveFsmSDA <= SlaveData(7);
                        if SlaveBit = "000" then
                            SlaveFsmSDA <= '1';
                            sxc_tgl     <= not sxc_tgl;
                            ClearI2CSC  <= '0';
                            SlaveState  <= SlaveStateAck;
                        end if;
                    when SlaveStateNotAddressed =>
                        SlaveFsmSDA <= '1';
                end case;
            end if;
        end if;

        if resetn = '0' then
            I2CSNR    <= '0';
            I2CxSRX   <= (others => '0');
            srx_tgl   <= '0';
            sxc_tgl   <= '0';
            SlaveData <= (others => '0');
        end if;
    end process;

    -- === Events and flags ===
    -- mcb_d falls together with the I2CMSPS event, so that a read of I2CMCB = 0 finds I2CMSPS set.
    evt_proc: process(
        smclk,
        resetn,
        I2CMEN)
    begin
        if resetn = '0' then
            evt_tgl_d <= (others => '0');
            start2_d  <= '0';
            sja_d     <= '0';
        elsif rising_edge(smclk) then
            evt_tgl_d <= evt_tgl;
            start2_d  <= start2;
            sja_d     <= SlaveJustAddressed;
        end if;
        if resetn = '0' or I2CMEN = '0' then
            mcb_d <= '0';
        elsif rising_edge(smclk) then
            mcb_d <= I2CMCB;
        end if;
    end process;

    -- Events that set the flags
    start2  <= bool2sl(MasterState = MasterStateStart2);
    bus_evt <= (start2 and not start2_d) & (evt_tgl xor evt_tgl_d) & start_det & (stop_det and not StartSlaveRX);
    slv_evt <= (SlaveJustAddressed and not sja_d) & (scl_fall and I2CSTM and bool2sl(SlaveState = SlaveStateAck));

    -- Flag clears from status register writes
    sr_clr <= ((W1C(RegSlotI2CxSR)(15 downto 8) and wdata(15 downto 8) and (15 downto 8 => not WEn(1))) &
               (W1C(RegSlotI2CxSR)(7 downto 0) and wdata(7 downto 0) and (7 downto 0 => not WEn(0))))
              and (15 downto 0 => wrh_s(RegSlotI2CxSR));

    bus_clr <= sr_clr(I2CMSTS_LSB downto I2CMXC_LSB) &
               (sr_clr(I2CSTR_LSB downto I2CSPR_LSB) or (1 downto 0 => I2CMEN nor I2CSEN));

    -- Bus and master flags
    u_bus_flags: entity work.w1c_flags
        generic map (
            WIDTH => bus_evt'length,
            COUNT => 2
        )
        port map (
            clk    => smclk,
            ClkMem => ClkMem,
            resetn => resetn,
            evt    => bus_evt,
            clr    => bus_clr,
            new_q  => bus_new,
            flags  => bus_flags
        );

    -- Slave address and transmit flags
    u_slave_flags: entity work.w1c_flags
        generic map (
            WIDTH => slv_evt'length,
            COUNT => 2
        )
        port map (
            clk    => smclk,
            ClkMem => ClkMem,
            resetn => resetn,
            evt    => slv_evt,
            clr    => sr_clr(slv_evt'range),
            new_q  => slv_new,
            flags  => slv_flags
        );

    -- Brings the status levels to the register clock
    level_d <= I2CBS & mcb_d & I2CSTM;
    u_sync_level : entity work.sync
        generic map (
            WIDTH => 3,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => level_d,
            q      => level_q
        );

    -- Brings the slave byte toggles to the register clock
    rx_tgl_d <= sxc_tgl & srx_tgl;
    u_sync_rx_tgl : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => rx_tgl_d,
            q      => rx_tgl_q
        );

    -- I2CSNR holds the acknowledge bit of the last I2CSTXE event.
    rx_cap_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            srx_tgl_prev <= '0';
            snr_q        <= '0';
            I2CxMRX_mem  <= (others => '0');
            I2CxSRX_mem  <= (others => '0');
        elsif rising_edge(ClkMem) then
            srx_tgl_prev <= rx_tgl_q(0);
            if slv_new(I2CSTXE_LSB) = '1' then
                snr_q <= I2CSNR;
            elsif sr_clr(I2CSNR_LSB) = '1' then
                snr_q <= '0';
            end if;
            if bus_new(I2CMXC_LSB) = '1' then
                I2CxMRX_mem <= I2CxMRX;
            end if;
            if rx_tgl_q(0) /= srx_tgl_prev then
                I2CxSRX_mem <= I2CxSRX;
            end if;
        end if;
    end process;

    -- A clear takes only a flag that was already visible in the cycle before.
    sxc_clr  <= sr_clr(I2CSXC_LSB) and sxc_seen;
    sovf_clr <= sr_clr(I2CSOVF_LSB) and sovf_seen;

    -- A byte that arrives with a clear wins over it. I2CSXC follows I2CxSRX_mem by one edge, so that the byte's own
    -- I2CSXC never looks like an overflow.
    sxc_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            sxc_tgl_prev <= (others => '0');
            I2CSXC       <= '0';
            I2CSOVF      <= '0';
            sxc_seen     <= '0';
            sovf_seen    <= '0';
        elsif rising_edge(ClkMem) then
            sxc_tgl_prev <= sxc_tgl_prev(0) & rx_tgl_q(1);
            sxc_seen     <= I2CSXC;
            sovf_seen    <= I2CSOVF;
            if sxc_clr = '1' then
                I2CSXC <= '0';
            end if;
            if sovf_clr = '1' then
                I2CSOVF <= '0';
            end if;
            if rx_tgl_q(0) /= srx_tgl_prev and I2CSXC = '1' and sxc_clr = '0' then
                I2CSOVF <= '1';
            end if;
            if sxc_tgl_prev(0) /= sxc_tgl_prev(1) then
                I2CSXC <= '1';
            end if;
        end if;
    end process;

    -- === Registers ===
    -- REGISTERED_READ false: the shared-bus bridge samples rdata_out combinationally.
    u_regs: entity work.periph_regs
        generic map (
            NWORDS          => NWORDS,
            RSTVAL          => RSTVAL,
            IMPL            => IMPL,
            W1C             => W1C,
            WOSET           => WOSET,
            WOT             => WOT,
            PULSE           => PULSE,
            RCLR            => RCLR,
            HWOWN           => HWOWN,
            RSTVAL_OR       => RSTVAL_OR_I2C,
            STROBE_HOLD     => true,
            REGISTERED_READ => false
        )
        port map (
            ClkMem      => ClkMem,
            resetn      => resetn,
            EnMemPeriph => EnMemPeriph,
            WEn         => WEn,
            MABPart     => MABPart,
            wdata       => wdata,
            rdata_out   => rdata_out,
            regs        => regs_q,
            wr_inhibit  => wr_inh,
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s,
            wr_hit      => wrh_s
        );

    -- Read values that do not come from storage
    hw_rd_s <= (
        RegSlotI2CxSR  => pad(I2CxSR),
        RegSlotI2CxMRX => pad(I2CxMRX_mem),
        RegSlotI2CxSRX => pad(I2CxSRX_mem),
        others         => (others => '0')
    );

    -- Transmit data is ignored while the master is off
    wr_inh <= (
        RegSlotI2CxMTX => not I2CMEN,
        others         => '0'
    );

    -- Writes to the command and transmit registers
    fcr_wr <= acc_s(RegSlotI2CxFCR) and not WEn(0);
    mtx_wr <= acc_s(RegSlotI2CxMTX) and not WEn(0);

    -- Command bits, set by software and cleared by the state machines
    cmd_proc: process(
        resetn,
        ClkMem,
        I2CMEN,
        I2CMCB,
        ClearI2CMST,
        ClearI2CMSP,
        ClearI2CMRB,
        ClearMasterWrite,
        ClearI2CSC,
        I2CSCS)
    begin
        if rising_edge(ClkMem) then
            if fcr_wr = '1' then
                if wdata(I2CSC_LSB) = '1' then
                    I2CSC <= '1';
                end if;
                if wdata(I2CMST_LSB) = '1' then
                    I2CMST <= '1';
                end if;
                if wdata(I2CMSP_LSB) = '1' and I2CMCB = '1' then
                    I2CMSP <= '1';
                end if;
                if wdata(I2CMRB_LSB) = '1' and I2CMCB = '1' then
                    I2CMRB <= '1';
                end if;
            end if;
            if mtx_wr = '1' and I2CMEN = '1' then
                MasterWrite <= '1';
            end if;
        end if;
        if resetn = '0' or ClearI2CMST = '1' or I2CMEN = '0' then
            I2CMST <= '0';
        end if;
        if resetn = '0' or ClearI2CMSP = '1' or I2CMCB = '0' then
            I2CMSP <= '0';
        end if;
        if resetn = '0' or ClearI2CMRB = '1' or I2CMCB = '0' then
            I2CMRB <= '0';
        end if;
        if resetn = '0' or ClearMasterWrite = '1' or I2CMEN = '0' then
            MasterWrite <= '0';
        end if;
        if resetn = '0' or ClearI2CSC = '1' or I2CSCS = '0' then
            I2CSC <= '0';
        end if;
    end process;

end behavioral;
