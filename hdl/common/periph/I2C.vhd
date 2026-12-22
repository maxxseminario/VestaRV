-- VestaRV: I2C controller
-- Combined master and slave on open-drain pads, one interrupt line per event. EnMemPeriph and WEn are active-low.
-- The slave is oversampled on smclk behind a synchronizer and spike filter, so SDA and SCL never clock a flop.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
library work;
use work.Constants.all;
use work.i2c_regs_pkg.all;

entity I2C is
    generic (
        default_SAD : std_logic_vector(6 downto 0) := (others => '0');
        PCLK_HZ     : natural := 24000000;
        SCL_MAX_HZ  : natural := 400000
    );
    port (
        smclk       : in  std_logic;
        resetn      : in  std_logic;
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

        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        SDA_IN      : in  std_logic;
        SDA_OUT     : out std_logic;
        SDA_DIR     : out std_logic;
        SDA_REN_in  : in  std_logic;
        SDA_REN     : out std_logic;

        SCL_IN      : in  std_logic;
        SCL_OUT     : out std_logic;
        SCL_DIR     : out std_logic;
        SCL_REN_in  : in  std_logic;
        SCL_REN     : out sl
    );
end I2C;

architecture behavioral of I2C is

    constant MIN_PCLK_PER_SCL : natural := 32;

    constant RSTVAL_OR_I2C : reg_arr_t := (RegSlotI2CxAR => pad(default_SAD),
                                           others        => (others => '0'));

    type MasterState_t is (
        MasterStateStart1, MasterStateStart2,
        MasterStateDataTransmitter1, MasterStateDataTransmitter2,
        MasterStateDataTransmitter3, MasterStateDataTransmitter4,
        MasterStateAckTransmitter1, MasterStateAckTransmitter2, MasterStateAckTransmitter3, MasterStateAckTransmitter4,
        MasterStateDataReceiver1, MasterStateDataReceiver2, MasterStateDataReceiver3, MasterStateDataReceiver4,
        MasterStateAckReceiver1, MasterStateAckReceiver2, MasterStateAckReceiver3, MasterStateAckReceiver4,
        MasterStateStop1, MasterStateStop2, MasterStateStop3);
    type SlaveState_t is (SlaveStateAddr, SlaveStateAck, SlaveStateReceiver,
                          SlaveStateTransmitter, SlaveStateNotAddressed);

    signal regs_q, hw_rd_s, w1c_s : reg_arr_t;
    signal acc_s, wrh_s, wr_inh   : std_logic_vector(0 to NWORDS-1);
    signal fcr_wr, mtx_wr         : std_logic;

    signal I2CxCR                                : std_logic_vector(21 downto 0);
    signal I2CxSR, I2CxSR_mem, I2CxSR_rd         : std_logic_vector(15 downto 0);
    signal sr_sync_d                             : std_logic_vector(15 downto 0);
    signal sr_clr_now, sr_clr_pipe0, sr_clr_pipe1 : std_logic_vector(15 downto 0);
    signal I2CxMTX, I2CxMRX, I2CxMRX_mem         : std_logic_vector(7 downto 0);
    signal I2CxSTX, I2CxSRX, I2CxSRX_mem         : std_logic_vector(7 downto 0);
    signal I2CxAR, I2CxAMR                       : std_logic_vector(6 downto 0);
    signal srx_tgl, mrx_tgl, sxc_tgl             : std_logic;
    signal srx_tgl_prev, mrx_tgl_prev            : std_logic;
    signal sxc_tgl_prev                          : std_logic_vector(1 downto 0);
    signal rx_tgl_d, rx_tgl_q                    : std_logic_vector(2 downto 0);

    signal I2CMDIV                               : std_logic_vector(3 downto 0);
    signal I2CGCE, I2CSN, I2CSCS, I2CSEN, I2CMEN : std_logic;
    signal I2CSC, I2CMRB, I2CMSP, I2CMST         : std_logic;
    signal I2CSTR, I2CSPR, I2CMXC, I2CMNR        : std_logic;
    signal I2CMTXE, I2CMARB, I2CMSPS, I2CMSTS    : std_logic;
    signal I2CSXC, I2CSNR, I2CSOVF, I2CSTXE      : std_logic;
    signal I2CSA, I2CSTM, I2CMCB, I2CBS          : std_logic;

    signal ClearI2CSPR, ClearI2CSTR              : std_logic;
    signal ClearI2CMXC, ClearI2CMNR, ClearI2CMTXE : std_logic;
    signal ClearI2CMARB, ClearI2CMSPS, ClearI2CMSTS : std_logic;
    signal ClearI2CSNR, ClearI2CSTXE, ClearI2CSA : std_logic;
    signal ClearI2CMST, ClearI2CMSP, ClearI2CMRB : std_logic;
    signal MasterWrite, ClearMasterWrite         : std_logic;
    signal StartSlaveRX, ClearStartSlaveRX       : std_logic;

    signal ClkMaster, EnClkMaster                : std_logic;
    signal MasterSDA, MasterSCL                  : std_logic;
    signal MasterState                           : MasterState_t;
    signal MasterBit                             : std_logic_vector(2 downto 0);
    signal MasterData                            : std_logic_vector(7 downto 0);

    signal SlaveSDA, SlaveFsmSDA, SlaveSCL       : std_logic;
    signal SDA_LAT, SlaveJustAddressed, ClearI2CSC : std_logic;
    signal SlaveState                            : SlaveState_t;
    signal SlaveBit                              : std_logic_vector(2 downto 0);
    signal SlaveData                             : std_logic_vector(7 downto 0);

    signal pin_sync_d, pin_sync_q                : std_logic_vector(1 downto 0);
    signal sda_s, sda_h1, sda_h2, sda_f, sda_fd  : std_logic;
    signal scl_s, scl_h1, scl_h2, scl_f, scl_fd  : std_logic;
    signal scl_rise, scl_fall                    : std_logic;
    signal start_det, stop_det                   : std_logic;

begin

    assert PCLK_HZ >= MIN_PCLK_PER_SCL * SCL_MAX_HZ
        report "I2C: peripheral clock " & integer'image(PCLK_HZ)
               & " Hz is below the " & integer'image(MIN_PCLK_PER_SCL)
               & "x minimum for SCL_MAX_HZ " & integer'image(SCL_MAX_HZ)
               & " Hz; the oversampled slave cannot follow that bus."
        severity failure;

    I2CxCR  <= regs_q(RegSlotI2CxCR)(I2CxCR'range);
    I2CxMTX <= regs_q(RegSlotI2CxMTX)(I2CxMTX'range);
    I2CxSTX <= regs_q(RegSlotI2CxSTX)(I2CxSTX'range);
    I2CxAR  <= regs_q(RegSlotI2CxAR)(I2CxAR'range);
    I2CxAMR <= regs_q(RegSlotI2CxAMR)(I2CxAMR'range);

    I2CMDIV <= I2CxCR(I2CMDIV_MSB downto I2CMDIV_LSB);
    I2CGCE  <= I2CxCR(I2CGCE_LSB);
    I2CSCS  <= I2CxCR(I2CSCS_LSB);
    I2CSN   <= I2CxCR(I2CSN_LSB);
    I2CSEN  <= I2CxCR(I2CSEN_LSB);
    I2CMEN  <= I2CxCR(I2CMEN_LSB);

    I2CxSR <= I2CBS & I2CMCB & I2CSTM & I2CSA & I2CSTXE & I2CSOVF & I2CSNR & I2CSXC &
              I2CMSTS & I2CMSPS & I2CMARB & I2CMTXE & I2CMNR & I2CMXC & I2CSTR & I2CSPR;

    SDA_OUT <= '0';
    SCL_OUT <= '0';
    SDA_REN <= SDA_REN_in;
    SCL_REN <= SCL_REN_in;
    SDA_DIR <= not MasterSDA when I2CMCB = '1' else not SlaveSDA;
    SCL_DIR <= not MasterSCL when I2CMCB = '1' else not SlaveSCL;

    irq_str  <= I2CSTR  and I2CxCR(I2CSTRIE_LSB);
    irq_spr  <= I2CSPR  and I2CxCR(I2CSPRIE_LSB);
    irq_msts <= I2CMSTS and I2CxCR(I2CMSTSIE_LSB);
    irq_msps <= I2CMSPS and I2CxCR(I2CMSPSIE_LSB);
    irq_marb <= I2CMARB and I2CxCR(I2CMARBIE_LSB);
    irq_mtxe <= I2CMTXE and I2CxCR(I2CMTXEIE_LSB);
    irq_mnr  <= I2CMNR  and I2CxCR(I2CMNRIE_LSB);
    irq_mxc  <= I2CMXC  and I2CxCR(I2CMXCIE_LSB);
    irq_sa   <= I2CSA   and I2CxCR(I2CSAIE_LSB);
    irq_stxe <= I2CSTXE and I2CxCR(I2CSTXEIE_LSB);
    irq_sovf <= I2CSOVF and I2CxCR(I2CSOVFIE_LSB);
    irq_snr  <= I2CSNR  and I2CxCR(I2CSNRIE_LSB);
    irq_sxc  <= I2CSXC  and I2CxCR(I2CSXCIE_LSB);

    pin_sync_d <= SDA_IN & SCL_IN;

    u_sync_pins : entity work.sync
        generic map (WIDTH => 2, DEPTH => 2, RST_VAL => "11")
        port map (clk => smclk, areset => resetn, d => pin_sync_d, q => pin_sync_q);

    sda_s <= pin_sync_q(1);
    scl_s <= pin_sync_q(0);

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

    scl_rise  <= scl_f and not scl_fd;
    scl_fall  <= not scl_f and scl_fd;
    start_det <= not sda_f and sda_fd and scl_f and scl_fd;
    stop_det  <= sda_f and not sda_fd and scl_f and scl_fd;

    process(resetn, I2CMEN, I2CSEN, ClearStartSlaveRX, smclk)
    begin
        if resetn = '0' or (I2CMEN = '0' and I2CSEN = '0') or ClearStartSlaveRX = '1' then
            StartSlaveRX <= '0';
        elsif rising_edge(smclk) then
            if start_det = '1' then
                StartSlaveRX <= '1';
            end if;
        end if;
    end process;

    process(resetn, I2CMEN, I2CSEN, ClearI2CSTR, smclk)
    begin
        if resetn = '0' or (I2CMEN = '0' and I2CSEN = '0') or ClearI2CSTR = '1' then
            I2CSTR <= '0';
        elsif rising_edge(smclk) then
            if start_det = '1' then
                I2CSTR <= '1';
            end if;
        end if;
    end process;

    process(resetn, I2CMEN, I2CSEN, smclk)
    begin
        if resetn = '0' or (I2CMEN = '0' and I2CSEN = '0') then
            ClearStartSlaveRX <= '0';
        elsif rising_edge(smclk) then
            if scl_fall = '1' then
                ClearStartSlaveRX <= StartSlaveRX;
            end if;
        end if;
    end process;

    process(resetn, I2CMEN, I2CSEN, StartSlaveRX, ClearI2CSPR, smclk)
    begin
        if resetn = '0' or (I2CMEN = '0' and I2CSEN = '0') then
            I2CBS <= '0';
        elsif StartSlaveRX = '1' then
            I2CBS <= '1';
        elsif rising_edge(smclk) then
            if stop_det = '1' then
                I2CBS <= '0';
                I2CSPR <= '1';
            end if;
        end if;

        if resetn = '0' or (I2CMEN = '0' and I2CSEN = '0') or ClearI2CSPR = '1' then
            I2CSPR <= '0';
        end if;
    end process;

    EnClkMaster <= I2CMST or ClearI2CMST or I2CMCB;

    CGMaster: entity work.ClkDivPower2
        generic map (nbits => 4)
        port map (resetn => resetn, En => EnClkMaster, ClkIn => smclk, DivSel => I2CMDIV, ClkOut => ClkMaster);

    process(resetn, I2CMEN, ClearI2CMXC, ClearI2CMNR, ClearI2CMTXE, ClearI2CMARB, ClearI2CMSPS, ClearI2CMSTS, ClkMaster)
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
        elsif rising_edge(ClkMaster) then
            ClearI2CMST      <= '0';
            ClearI2CMSP      <= '0';
            ClearMasterWrite <= '0';
            ClearI2CMRB      <= '0';

            case MasterState is
                when MasterStateStart1 =>
                    ClearI2CMST <= '1';
                    MasterBit   <= "111";
                    MasterSCL   <= '1';
                    if (I2CMCB = '1' or I2CBS = '0') and MasterSCL = '1' then
                        I2CMSTS     <= '1';
                        I2CMCB      <= '1';
                        MasterSDA   <= '0';
                        MasterState <= MasterStateStart2;
                    end if;
                when MasterStateStart2 =>
                    MasterSCL <= '0';
                    if MasterWrite = '1' then
                        ClearMasterWrite <= '1';
                        MasterData       <= I2CxMTX;
                        MasterState      <= MasterStateDataTransmitter1;
                    end if;
                when MasterStateDataTransmitter1 =>
                    MasterSDA  <= MasterData(7);
                    MasterData <= MasterData(6 downto 0) & '1';
                    if ClearMasterWrite = '1' then
                        I2CMTXE <= '1';
                    end if;
                    MasterState <= MasterStateDataTransmitter2;
                when MasterStateDataTransmitter2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateDataTransmitter3;
                when MasterStateDataTransmitter3 =>
                    if SCL_IN = '1' then
                        if SDA_IN /= MasterSDA then
                            I2CMARB     <= '1';
                            MasterSDA   <= '1';
                            MasterState <= MasterStateStop1;
                        else
                            MasterState <= MasterStateDataTransmitter4;
                        end if;
                    end if;
                when MasterStateDataTransmitter4 =>
                    MasterSCL <= '0';
                    MasterBit <= MasterBit - 1;
                    if MasterBit = "000" then
                        MasterState <= MasterStateAckTransmitter1;
                    else
                        MasterState <= MasterStateDataTransmitter1;
                    end if;
                when MasterStateAckTransmitter1 =>
                    MasterSDA   <= '1';
                    MasterState <= MasterStateAckTransmitter2;
                when MasterStateAckTransmitter2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateAckTransmitter3;
                when MasterStateAckTransmitter3 =>
                    if SCL_IN = '1' then
                        if SDA_IN = '1' then
                            I2CMNR <= '1';
                        end if;
                        MasterState <= MasterStateAckTransmitter4;
                    end if;
                when MasterStateAckTransmitter4 =>
                    MasterSCL <= '0';
                    if MasterSCL = '1' then
                        I2CMXC <= '1';
                    end if;
                    if I2CMSP = '1' then
                        MasterState <= MasterStateStop1;
                    elsif I2CMST = '1' then
                        MasterState <= MasterStateStart1;
                    elsif MasterWrite = '1' then
                        ClearMasterWrite <= '1';
                        MasterData       <= I2CxMTX;
                        MasterState      <= MasterStateDataTransmitter1;
                    elsif I2CMRB = '1' then
                        MasterState <= MasterStateDataReceiver1;
                    end if;
                when MasterStateDataReceiver1 =>
                    MasterSDA   <= '1';
                    MasterState <= MasterStateDataReceiver2;
                    ClearI2CMRB <= '1';
                when MasterStateDataReceiver2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateDataReceiver3;
                when MasterStateDataReceiver3 =>
                    if SCL_IN = '1' then
                        MasterData  <= MasterData(6 downto 0) & SDA_IN;
                        MasterState <= MasterStateDataReceiver4;
                    end if;
                when MasterStateDataReceiver4 =>
                    MasterSCL <= '0';
                    MasterBit <= MasterBit - 1;
                    if MasterBit = "000" then
                        if MasterSCL = '1' then
                            I2CMXC  <= '1';
                            I2CxMRX <= MasterData;
                            mrx_tgl <= not mrx_tgl;
                        end if;
                        if I2CMRB = '1' or I2CMST = '1' or I2CMSP = '1' then
                            MasterState <= MasterStateAckReceiver1;
                        else
                            MasterBit <= "000";
                        end if;
                    else
                        MasterState <= MasterStateDataReceiver1;
                    end if;
                when MasterStateAckReceiver1 =>
                    MasterSDA   <= I2CMSP or I2CMST;
                    MasterState <= MasterStateAckReceiver2;
                when MasterStateAckReceiver2 =>
                    MasterSCL   <= '1';
                    MasterState <= MasterStateAckReceiver3;
                when MasterStateAckReceiver3 =>
                    if SDA_IN = '1' then
                        I2CMNR <= '1';
                    end if;
                    MasterState <= MasterStateAckReceiver4;
                when MasterStateAckReceiver4 =>
                    MasterSCL <= '0';
                    if I2CMSP = '1' then
                        MasterState <= MasterStateStop1;
                    elsif I2CMST = '1' then
                        if MasterSCL = '0' then
                            MasterState <= MasterStateStart1;
                            MasterSCL   <= '1';
                        end if;
                    else
                        MasterState <= MasterStateDataReceiver1;
                    end if;
                when MasterStateStop1 =>
                    MasterSDA   <= '0';
                    MasterState <= MasterStateStop2;
                when MasterStateStop2 =>
                    MasterSCL        <= '1';
                    ClearI2CMST      <= '1';
                    ClearI2CMSP      <= '1';
                    ClearI2CMRB      <= '1';
                    ClearMasterWrite <= '1';
                    MasterState      <= MasterStateStop3;
                when MasterStateStop3 =>
                    MasterSDA   <= '1';
                    I2CMSPS     <= '1';
                    I2CMCB      <= '0';
                    MasterState <= MasterStateStart1;
            end case;
        end if;

        if resetn = '0' or ClearI2CMXC = '1' then
            I2CMXC <= '0';
        end if;
        if resetn = '0' or ClearI2CMNR = '1' then
            I2CMNR <= '0';
        end if;
        if resetn = '0' or ClearI2CMTXE = '1' then
            I2CMTXE <= '0';
        end if;
        if resetn = '0' or ClearI2CMARB = '1' then
            I2CMARB <= '0';
        end if;
        if resetn = '0' or ClearI2CMSPS = '1' then
            I2CMSPS <= '0';
        end if;
        if resetn = '0' or ClearI2CMSTS = '1' then
            I2CMSTS <= '0';
        end if;
        if resetn = '0' then
            I2CxMRX <= (others => '0');
            mrx_tgl <= '0';
        end if;
    end process;

    process(resetn, I2CSEN, I2CBS, I2CMCB, smclk)
    begin
        if resetn = '0' or I2CSEN = '0' or I2CBS = '0' or I2CMCB = '1' then
            SDA_LAT <= '0';
        elsif rising_edge(smclk) then
            if scl_rise = '1' then
                SDA_LAT <= sda_f;
            end if;
        end if;
    end process;

    SlaveSDA <= I2CSN when (SlaveJustAddressed = '1' or I2CSTM = '0') and SlaveState = SlaveStateAck else SlaveFsmSDA;
    SlaveSCL <= '0' when I2CSCS = '1' and I2CSC = '0' and SlaveState = SlaveStateAck else '1';

    process(resetn, I2CSEN, I2CBS, StartSlaveRX, I2CMCB, ClearI2CSNR, ClearI2CSTXE, ClearI2CSA, smclk)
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
                SlaveBit           <= SlaveBit - 1;
                SlaveData          <= SlaveData(6 downto 0) & SDA_LAT;

                case SlaveState is
                    when SlaveStateAddr =>
                        if SlaveBit = "000" then
                            if ((SlaveData(6 downto 0) xnor I2CxAR) or I2CxAMR) = "1111111"
                                or (I2CGCE = '1' and SlaveData(6 downto 0) = "0000000" and SDA_LAT = '0') then
                                I2CSA   <= '1';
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
                    when SlaveStateAck =>
                        SlaveFsmSDA <= '1';
                        if I2CSTM = '1' then
                            I2CSNR      <= SDA_LAT;
                            SlaveData   <= I2CxSTX(6 downto 0) & '0';
                            I2CSTXE     <= '1';
                            SlaveFsmSDA <= I2CxSTX(7) or SDA_LAT;
                            SlaveState  <= SlaveStateTransmitter;
                        else
                            SlaveState <= SlaveStateReceiver;
                        end if;
                        SlaveBit <= "111";
                    when SlaveStateReceiver =>
                        if SlaveBit = "000" then
                            I2CxSRX <= SlaveData(6 downto 0) & SDA_LAT;
                            srx_tgl <= not srx_tgl;
                            sxc_tgl     <= not sxc_tgl;
                            SlaveFsmSDA <= '1';
                            ClearI2CSC  <= '0';
                            SlaveState  <= SlaveStateAck;
                        end if;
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

        if resetn = '0' or ClearI2CSNR = '1' then
            I2CSNR <= '0';
        end if;
        if resetn = '0' or ClearI2CSTXE = '1' then
            I2CSTXE <= '0';
        end if;
        if resetn = '0' or ClearI2CSA = '1' then
            I2CSA <= '0';
        end if;
        if resetn = '0' then
            I2CxSRX   <= (others => '0');
            srx_tgl   <= '0';
            sxc_tgl   <= '0';
            SlaveData <= (others => '0');
        end if;
    end process;

    sr_sync_d <= I2CxSR;
    u_sync_I2CxSR : entity work.sync
        generic map (WIDTH => 16, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => sr_sync_d, q => I2CxSR_mem);

    rx_tgl_d <= sxc_tgl & srx_tgl & mrx_tgl;
    u_sync_rx_tgl : entity work.sync
        generic map (WIDTH => 3, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => rx_tgl_d, q => rx_tgl_q);

    rx_cap_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            mrx_tgl_prev <= '0';
            srx_tgl_prev <= '0';
            I2CxMRX_mem  <= (others => '0');
            I2CxSRX_mem  <= (others => '0');
        elsif rising_edge(ClkMem) then
            mrx_tgl_prev <= rx_tgl_q(0);
            srx_tgl_prev <= rx_tgl_q(1);
            if rx_tgl_q(0) /= mrx_tgl_prev then
                I2CxMRX_mem <= I2CxMRX;
            end if;
            if rx_tgl_q(1) /= srx_tgl_prev then
                I2CxSRX_mem <= I2CxSRX;
            end if;
        end if;
    end process;

    -- A byte that arrives with a clear wins over it. I2CSXC follows I2CxSRX_mem by one edge, so that the byte's own
    -- I2CSXC never looks like an overflow.
    sxc_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            sxc_tgl_prev <= (others => '0');
            I2CSXC       <= '0';
            I2CSOVF      <= '0';
        elsif rising_edge(ClkMem) then
            sxc_tgl_prev <= sxc_tgl_prev(0) & rx_tgl_q(2);
            if sr_clr_now(I2CSXC_LSB) = '1' then
                I2CSXC <= '0';
            end if;
            if sr_clr_now(I2CSOVF_LSB) = '1' then
                I2CSOVF <= '0';
            end if;
            if rx_tgl_q(1) /= srx_tgl_prev and I2CSXC = '1' and sr_clr_now(I2CSXC_LSB) = '0' then
                I2CSOVF <= '1';
            end if;
            if sxc_tgl_prev(0) /= sxc_tgl_prev(1) then
                I2CSXC <= '1';
            end if;
        end if;
    end process;

    -- A cleared flag is masked from reads for the two ClkMem edges its clear takes to cross back.
    sr_clr_now <= (W1C(RegSlotI2CxSR)(15 downto 8) and wdata(15 downto 8) and (15 downto 8 => not WEn(1))) &
                  (W1C(RegSlotI2CxSR)(7 downto 0) and wdata(7 downto 0) and (7 downto 0 => not WEn(0)))
                  when wrh_s(RegSlotI2CxSR) = '1' else (others => '0');

    sr_shadow_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            sr_clr_pipe0 <= (others => '0');
            sr_clr_pipe1 <= (others => '0');
        elsif rising_edge(ClkMem) then
            sr_clr_pipe0 <= sr_clr_now;
            sr_clr_pipe1 <= sr_clr_pipe0;
        end if;
    end process;

    I2CxSR_rd <= I2CxSR_mem and not (sr_clr_pipe0 or sr_clr_pipe1);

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
            REGISTERED_READ => false)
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
            wr_hit      => wrh_s,
            w1c_hit     => w1c_s);

    hw_rd_s <= (RegSlotI2CxSR  => pad(I2CxSR_rd),
                RegSlotI2CxMRX => pad(I2CxMRX_mem),
                RegSlotI2CxSRX => pad(I2CxSRX_mem),
                others         => (others => '0'));

    wr_inh <= (RegSlotI2CxMTX => not I2CMEN, others => '0');

    ClearI2CSPR  <= w1c_s(RegSlotI2CxSR)(I2CSPR_LSB)  or sr_clr_now(I2CSPR_LSB)
                    or sr_clr_pipe0(I2CSPR_LSB)  or sr_clr_pipe1(I2CSPR_LSB);
    ClearI2CSTR  <= w1c_s(RegSlotI2CxSR)(I2CSTR_LSB)  or sr_clr_now(I2CSTR_LSB)
                    or sr_clr_pipe0(I2CSTR_LSB)  or sr_clr_pipe1(I2CSTR_LSB);
    ClearI2CMXC  <= w1c_s(RegSlotI2CxSR)(I2CMXC_LSB)  or sr_clr_now(I2CMXC_LSB)
                    or sr_clr_pipe0(I2CMXC_LSB)  or sr_clr_pipe1(I2CMXC_LSB);
    ClearI2CMNR  <= w1c_s(RegSlotI2CxSR)(I2CMNR_LSB)  or sr_clr_now(I2CMNR_LSB)
                    or sr_clr_pipe0(I2CMNR_LSB)  or sr_clr_pipe1(I2CMNR_LSB);
    ClearI2CMTXE <= w1c_s(RegSlotI2CxSR)(I2CMTXE_LSB) or sr_clr_now(I2CMTXE_LSB)
                    or sr_clr_pipe0(I2CMTXE_LSB) or sr_clr_pipe1(I2CMTXE_LSB);
    ClearI2CMARB <= w1c_s(RegSlotI2CxSR)(I2CMARB_LSB) or sr_clr_now(I2CMARB_LSB)
                    or sr_clr_pipe0(I2CMARB_LSB) or sr_clr_pipe1(I2CMARB_LSB);
    ClearI2CMSPS <= w1c_s(RegSlotI2CxSR)(I2CMSPS_LSB) or sr_clr_now(I2CMSPS_LSB)
                    or sr_clr_pipe0(I2CMSPS_LSB) or sr_clr_pipe1(I2CMSPS_LSB);
    ClearI2CMSTS <= w1c_s(RegSlotI2CxSR)(I2CMSTS_LSB) or sr_clr_now(I2CMSTS_LSB)
                    or sr_clr_pipe0(I2CMSTS_LSB) or sr_clr_pipe1(I2CMSTS_LSB);
    ClearI2CSNR  <= w1c_s(RegSlotI2CxSR)(I2CSNR_LSB)  or sr_clr_now(I2CSNR_LSB)
                    or sr_clr_pipe0(I2CSNR_LSB)  or sr_clr_pipe1(I2CSNR_LSB);
    ClearI2CSTXE <= w1c_s(RegSlotI2CxSR)(I2CSTXE_LSB) or sr_clr_now(I2CSTXE_LSB)
                    or sr_clr_pipe0(I2CSTXE_LSB) or sr_clr_pipe1(I2CSTXE_LSB);
    ClearI2CSA   <= w1c_s(RegSlotI2CxSR)(I2CSA_LSB)   or sr_clr_now(I2CSA_LSB)
                    or sr_clr_pipe0(I2CSA_LSB)   or sr_clr_pipe1(I2CSA_LSB);

    fcr_wr <= acc_s(RegSlotI2CxFCR) and not WEn(0);
    mtx_wr <= acc_s(RegSlotI2CxMTX) and not WEn(0);

    cmd_proc: process(resetn, ClkMem, I2CMEN, I2CMCB, ClearI2CMST, ClearI2CMSP, ClearI2CMRB,
                      ClearMasterWrite, ClearI2CSC, I2CSCS)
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
