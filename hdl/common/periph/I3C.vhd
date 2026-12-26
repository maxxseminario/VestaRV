-- VestaRV: I3C controller
-- MIPI I3C Basic controller: SDR private transfers, common command codes, dynamic address assignment with a four-entry
-- device table, in-band interrupts and legacy I2C. EnMemPeriph and WEn are active-low.
-- The registers and the device table run on ClkMem, the interrupt sensor on clk, the framer on a baud clock gated from
-- the inverted clk.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.i3c_regs_pkg.all;

entity I3C is
    port (
        -- Clock and reset
        clk         : in  std_logic;
        resetn      : in  std_logic;

        -- Interrupts
        irq_tc      : out std_logic;
        irq_rxf     : out std_logic;
        irq_txe     : out std_logic;
        irq_nack    : out std_logic;
        irq_eod     : out std_logic;
        irq_arb     : out std_logic;
        irq_daa     : out std_logic;
        irq_ibi     : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Bus pins
        SDA_IN      : in  std_logic;
        SDA_OUT     : out std_logic;
        SDA_DIR     : out std_logic;
        SCL_IN      : in  std_logic;
        SCL_OUT     : out std_logic;
        SCL_DIR     : out std_logic
    );
end I3C;

architecture behavioral of I3C is

    -- === Types and functions ===
    -- Framer phases; the T bit after a byte is its parity or tells whether more data follows
    type ph_t is (
        P_IDLE,
        P_START,
        P_RESTART,
        P_ADDR,
        P_ACK,
        P_WLOAD,
        P_WDATA,
        P_WDATA_T,
        P_RDATA,
        P_RDATA_T,
        P_RWAIT,
        P_STOP,
        P_DONE,
        P_CCCOP,
        P_CCCOP_T,
        P_DAA_RESTART,
        P_DAA_HDR,
        P_DAA_HDR_ACK,
        P_DAA_ARB,
        P_DAA_CAPTURE,
        P_DAA_ASSIGN,
        P_DAA_ASSIGN_ACK,
        P_DASA_RESTART,
        P_DASA_HDR,
        P_DASA_HDR_ACK,
        P_DASA_DATA,
        P_DASA_DATA_T,
        P_IBI_HDR,
        P_IBI_ACK,
        P_IBI_MDB,
        P_IBI_MDB_T,
        P_IBI_CAPTURE
    );
    signal ph      : ph_t;
    signal next_ph : ph_t;

    -- Device table fields
    type dat_addr_arr is array (0 to 3) of std_logic_vector(6 downto 0);
    type dat_pid_arr  is array (0 to 3) of std_logic_vector(47 downto 0);
    type dat_byte_arr is array (0 to 3) of std_logic_vector(7 downto 0);

    -- Table entries that hold a given address
    function dat_hit(
        valid : std_logic_vector(0 to 3);
        addr  : dat_addr_arr;
        key   : std_logic_vector(6 downto 0))
        return std_logic_vector is
        variable h : std_logic_vector(0 to 3);
    begin
        for i in h'range loop
            h(i) := bool2sl(valid(i) = '1' and addr(i) = key);
        end loop;
        return h;
    end function;

    -- Lowest entry that is set, or the last one
    function first_of(h : std_logic_vector(0 to 3)) return natural is
        variable r : natural range 0 to 3 := 3;
    begin
        for i in 2 downto 0 loop
            if h(i) = '1' then
                r := i;
            end if;
        end loop;
        return r;
    end function;

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal wrh_s   : std_logic_vector(0 to NWORDS-1);
    signal cr_q    : word;
    signal cmd_q   : word;
    signal rx_rd   : word;
    signal dat_rd  : word;
    signal pid_rd  : word;
    signal info_rd : word;
    signal ibi_rd  : word;

    -- Received byte, events and flags
    signal I3CxRX     : std_logic_vector(7 downto 0);
    signal I3CxRX_mem : std_logic_vector(7 downto 0);
    signal sr_clr     : std_logic_vector(10 downto 0);
    signal evt_tgl    : std_logic_vector(I3CDAAFULL_LSB downto I3CTCIF_LSB);
    signal evt_tgl_d  : std_logic_vector(I3CDAAFULL_LSB downto I3CTCIF_LSB);
    signal sr_evt     : std_logic_vector(I3CDAAFULL_LSB downto I3CTCIF_LSB);
    signal sr_new     : std_logic_vector(I3CDAAFULL_LSB downto I3CTCIF_LSB);
    signal sr_flags   : std_logic_vector(I3CDAAFULL_LSB downto I3CTCIF_LSB);
    signal sr_level   : std_logic_vector(1 downto 0);
    signal sr_level_q : std_logic_vector(1 downto 0);

    -- Handshake between the framer and the register clock
    constant HS_RX   : natural := 0;
    constant HS_IBI  : natural := 1;
    constant HS_DAT  : natural := 2;
    signal hs_req   : std_logic_vector(2 downto 0);
    signal hs_req_q : std_logic_vector(2 downto 0);
    signal hs_done  : std_logic;
    signal hs_ack   : std_logic;
    signal hs_ack_d : std_logic_vector(0 downto 0);
    signal hs_ack_q : std_logic_vector(0 downto 0);

    -- Launch and transmit requests
    signal launch_tgl    : std_logic;
    signal launch_done   : std_logic;
    signal i3c_launch    : std_logic;
    signal start_xfer    : std_logic;
    signal start_ibi     : std_logic;
    signal launch_pend   : std_logic;
    signal launch_run    : std_logic;
    signal tx_tgl        : std_logic;
    signal tx_done       : std_logic;
    signal tx_arm        : std_logic;
    signal req_d         : std_logic_vector(1 downto 0);
    signal req_q         : std_logic_vector(1 downto 0);
    signal ack_d         : std_logic_vector(1 downto 0);
    signal ack_q         : std_logic_vector(1 downto 0);
    signal launch_done_d : std_logic_vector(0 downto 0);
    signal launch_done_q : std_logic_vector(0 downto 0);
    signal ibip_d        : std_logic_vector(0 downto 0);
    signal ibip_q        : std_logic_vector(0 downto 0);
    signal q_en          : std_logic;
    signal live          : std_logic;
    signal busy          : std_logic;
    signal ibip_flag     : std_logic;

    -- Baud clock
    signal en_clk_baud_src : std_logic;
    signal clk_baud_src    : std_logic;
    signal en_clk_baud     : std_logic;
    signal clk_baud        : std_logic;
    signal pp_rate         : std_logic;
    signal baud_counter    : std_logic_vector(7 downto 0);
    signal baud_reload     : std_logic_vector(7 downto 0);

    -- Bit and byte progress
    signal sub       : natural range 0 to 3;
    signal bitno     : natural range 0 to 7;
    signal dbyte     : natural range 0 to 255;
    signal bit_end   : std_logic;
    signal phase_end : std_logic;
    signal tx_bits   : std_logic;
    signal rx_bits   : std_logic;
    signal shift     : std_logic_vector(7 downto 0);
    signal rx_acc    : std_logic_vector(7 downto 0);
    signal tx_byte   : std_logic_vector(7 downto 0);
    signal ack_r     : std_logic;
    signal eod       : std_logic;
    signal wt_parity : std_logic;

    -- What the end of a phase does besides starting the next one
    signal loads_byte  : std_logic;
    signal load_byte   : std_logic_vector(7 downto 0);
    signal starts_data : std_logic;
    signal ends_xfer   : std_logic;
    signal ends_daa    : std_logic;
    signal refused     : std_logic;
    signal evt_new     : std_logic_vector(I3CDAAFULL_LSB downto I3CTCIF_LSB);

    -- Settings of the current transfer
    signal t_addr     : std_logic_vector(6 downto 0);
    signal t_rnw      : std_logic;
    signal t_stopen   : std_logic;
    signal t_busmode  : std_logic;
    signal t_ppdata   : std_logic;
    signal t_ccc      : std_logic;
    signal t_cccdir   : std_logic;
    signal t_daarun   : std_logic;
    signal t_dasa     : std_logic;
    signal t_daa      : std_logic;
    signal t_dlen     : natural range 0 to 255;
    signal t_odbr     : std_logic_vector(7 downto 0);
    signal t_ppbr     : std_logic_vector(7 downto 0);
    signal t_cccop    : std_logic_vector(7 downto 0);
    signal hdr_byte   : std_logic_vector(7 downto 0);
    signal in_ccc_hdr : std_logic;
    signal last_byte  : std_logic;
    signal cmd_7e     : std_logic;
    signal arb_lost   : std_logic;

    -- Pin drivers
    signal sda_drv     : std_logic;
    signal sda_release : std_logic;
    signal sda_pp      : std_logic;
    signal scl_r       : std_logic;

    -- Device table
    signal dat_evalid    : std_logic_vector(0 to 3);
    signal dat_dynvalid  : std_logic_vector(0 to 3);
    signal dat_statvalid : std_logic_vector(0 to 3);
    signal dat_dynaddr   : dat_addr_arr;
    signal dat_stataddr  : dat_addr_arr;
    signal dat_pid       : dat_pid_arr;
    signal dat_bcr       : dat_byte_arr;
    signal dat_dcr       : dat_byte_arr;
    signal dat_idx       : natural range 0 to 7;

    -- Dynamic address assignment
    signal daa_bit     : natural range 0 to 63;
    signal daa_acc     : std_logic_vector(63 downto 0);
    signal daa_cap_idx : natural range 0 to 3;

    signal daa_free_idx    : natural range 0 to 3;
    signal dasa_idx        : natural range 0 to 3;
    signal ibi_dat_idx     : natural range 0 to 3;
    signal dasa_hit        : std_logic_vector(0 to 3);
    signal ibi_hit         : std_logic_vector(0 to 3);
    signal daa_has_free    : std_logic;
    signal dasa_match      : std_logic;
    signal daa_addr_parity : std_logic;
    signal daa_assign_addr : std_logic_vector(6 downto 0);

    -- Pin sampling and in-band interrupts
    signal pin_sync_d   : std_logic_vector(1 downto 0);
    signal pin_sync_q   : std_logic_vector(1 downto 0);
    signal sda_s        : std_logic;
    signal scl_s        : std_logic;
    signal sda_sd       : std_logic;
    signal scl_sd       : std_logic;
    signal start_det    : std_logic;
    signal ibi_req_s2   : std_logic;
    signal clr_ibi_req  : std_logic;
    signal t_ibien      : std_logic;
    signal ibi_bcr2     : std_logic;
    signal ibi_acc      : std_logic_vector(7 downto 0);
    signal ibi_mdb_acc  : std_logic_vector(7 downto 0);
    signal ibi_mdb      : std_logic_vector(7 downto 0);
    signal ibi_addr_cap : std_logic_vector(6 downto 0);
    signal ibi_addr     : std_logic_vector(6 downto 0);
    signal ibi_valid    : std_logic;
    signal ibi_hasdata  : std_logic;
    signal ibi_acked    : std_logic;

begin

    -- === Lookups and status ===
    -- Register fields
    cr_q  <= regs_q(SLOT_CR);
    cmd_q <= regs_q(SLOT_CMD);
    q_en  <= cr_q(I3CEN_LSB);
    live  <= resetn and q_en;

    -- In-band interrupt and busy levels
    with ph select sr_level(1) <=
        '1' when P_IBI_HDR | P_IBI_ACK | P_IBI_MDB | P_IBI_MDB_T | P_IBI_CAPTURE,
        '0' when others;
    sr_level(0) <= busy;

    -- Parity bit of the byte being sent
    wt_parity <= odd_parity(tx_byte);

    -- Free table entry for the next assigned device
    daa_free_idx    <= first_of(not dat_evalid);
    daa_has_free    <= or_reduct(not dat_evalid);
    daa_assign_addr <= dat_dynaddr(daa_free_idx);
    daa_addr_parity <= odd_parity(daa_assign_addr);

    -- Table entry with the static address
    dasa_hit   <= dat_hit(dat_statvalid, dat_stataddr, t_addr);
    dasa_idx   <= first_of(dasa_hit);
    dasa_match <= or_reduct(dasa_hit);

    -- Table entry of the interrupting device
    ibi_hit     <= dat_hit(dat_dynvalid, dat_dynaddr, ibi_acc(7 downto 1));
    ibi_dat_idx <= first_of(ibi_hit);
    ibi_bcr2    <= or_reduct(ibi_hit) and dat_bcr(ibi_dat_idx)(2);

    -- Brings the status levels to the register clock
    u_sync_sr_level : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => sr_level,
            q      => sr_level_q
        );

    -- Previous toggles for the event detector
    evt_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            evt_tgl_d <= (others => '0');
        elsif rising_edge(clk) then
            evt_tgl_d <= evt_tgl;
        end if;
    end process;

    -- Events and flag clears
    sr_evt <= evt_tgl xor evt_tgl_d;
    sr_clr <= (W1C(SLOT_SR)(10 downto 8) and wdata(10 downto 8) and (10 downto 8 => wrh_s(SLOT_SR) and not WEn(1))) &
              (W1C(SLOT_SR)(7 downto 0)  and wdata(7 downto 0)  and (7 downto 0 => wrh_s(SLOT_SR) and not WEn(0)));

    -- Status flags
    u_flags: entity work.w1c_flags
        generic map (
            WIDTH => sr_evt'length,
            COUNT => 2
        )
        port map (
            clk    => clk,
            ClkMem => ClkMem,
            resetn => resetn,
            evt    => sr_evt,
            clr    => sr_clr(sr_evt'range),
            new_q  => sr_new,
            flags  => sr_flags
        );

    -- Copies the received byte to the register clock
    rx_cap_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            I3CxRX_mem <= (others => '0');
        elsif rising_edge(ClkMem) then
            if sr_new(I3CRXFULL_LSB) = '1' then
                I3CxRX_mem <= I3CxRX;
            end if;
        end if;
    end process;

    -- === Registers ===
    -- Receive data read value
    rx_rd <= (31 downto I3CxRX_mem'high + 1 => '0') & I3CxRX_mem;

    -- Selected device table entry
    dat_rd <= x"000" & dat_statvalid(dat_idx) & dat_stataddr(dat_idx) &
                       dat_dynvalid(dat_idx)  & dat_dynaddr(dat_idx)  &
                       dat_evalid(dat_idx)    & uint2slv(dat_idx, 3)
              when dat_idx < 4 else
              (31 downto 3 => '0') & uint2slv(dat_idx, 3);

    pid_rd  <= dat_pid(dat_idx)(31 downto 0) when dat_idx < 4 else (others => '0');

    info_rd <= dat_dcr(dat_idx) & dat_bcr(dat_idx) & dat_pid(dat_idx)(47 downto 32)
               when dat_idx < 4 else (others => '0');

    -- Last in-band interrupt
    ibi_rd <= (31 downto 18 => '0') &
              ibi_acked & ibi_hasdata & ibi_mdb & ibi_valid & ibi_addr;

    -- Read values that do not come from storage
    hw_rd_s <= (
        SLOT_RX      => rx_rd,
        SLOT_SR      => pad(sr_level_q(1) & ibip_flag & sr_flags & (sr_level_q(0) or launch_pend)),
        SLOT_DAT     => dat_rd,
        SLOT_DATPID  => pid_rd,
        SLOT_DATINFO => info_rd,
        SLOT_IBI     => ibi_rd,
        others       => (others => '0')
    );

    -- Register file
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NWORDS,
            RSTVAL      => RSTVAL,
            IMPL        => IMPL,
            W1C         => W1C,
            WOSET       => WOSET,
            WOT         => WOT,
            PULSE       => PULSE,
            RCLR        => RCLR,
            HWOWN       => HWOWN,
            RDTHRU      => "000001110",
            STROBE_HOLD => true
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
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s,
            wr_hit      => wrh_s
        );

    -- === Requests and handshakes ===
    -- A launch or a TX byte is pending while its toggle differs from the framer's done bit. Only a launched transaction
    -- refuses a launch: software that read I3CBUSY = 0 cannot know that an in-band interrupt has started since.
    launch_pend <= launch_tgl xor launch_done_q(0);

    -- Turns command and transmit writes into toggles
    req_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            launch_tgl <= '0';
            tx_tgl     <= '0';
        elsif rising_edge(ClkMem) then
            if acc_s(SLOT_CMD) = '1' and WEn(0) = '0' and q_en = '1' and launch_pend = '0' and
               ack_q(0) = '0' then
                launch_tgl <= not launch_tgl;
            end if;
            if acc_s(SLOT_TX) = '1' and WEn(0) = '0' then
                tx_tgl <= not ack_q(1);
            end if;
        end if;
    end process;

    -- Brings the requests to the framer
    req_d <= tx_tgl & launch_tgl;
    u_sync_req : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => req_d,
            q      => req_q
        );

    -- Requests that the framer has not taken yet
    i3c_launch <= req_q(0) xor launch_done;
    tx_arm     <= req_q(1) xor tx_done;

    -- Brings the framer state back to the register clock
    ack_d <= tx_done & launch_run;
    u_sync_ack : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => ack_d,
            q      => ack_q
        );

    -- One stage more than busy and launch_run take, so there is no gap between the pending launch and the running one.
    launch_done_d(0) <= launch_done;
    u_sync_launch_done : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 3
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => launch_done_d,
            q      => launch_done_q
        );

    -- Four-phase handshake with ClkMem. It holds the framer in P_RWAIT until I3CRXFULL is clear, and in P_IBI_CAPTURE
    -- and P_DAA_CAPTURE until ibi_result_proc and dat_proc have the result.
    u_sync_hs_req : entity work.sync
        generic map (
            WIDTH => 3,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => hs_req,
            q      => hs_req_q
        );

    -- Brings the answer back to the framer
    hs_ack_d(0) <= hs_ack;
    u_sync_hs_ack : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => hs_ack_d,
            q      => hs_ack_q
        );

    -- Answers when the register side is ready
    hs_ack_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            hs_ack <= '0';
        elsif rising_edge(ClkMem) then
            if hs_req_q = "000" then
                hs_ack <= '0';
            elsif hs_req_q(HS_DAT) = '1' or
                  (hs_req_q(HS_IBI) = '1' and sr_clr(I3CIBIP_LSB) = '0') or
                  (hs_req_q(HS_RX) = '1' and sr_flags(I3CRXFULL_LSB) = '0') then
                hs_ack <= '1';
            end if;
        end if;
    end process;

    -- === Device table ===
    -- Table writes from software and from address assignment
    dat_proc: process(ClkMem, resetn)
        variable idx_sel : natural range 0 to 7;
    begin
        if resetn = '0' then
            dat_evalid    <= (others => '0');
            dat_dynvalid  <= (others => '0');
            dat_statvalid <= (others => '0');
            dat_idx       <= 0;
        elsif rising_edge(ClkMem) then
            if WEn(0) = '0' then
                if acc_s(SLOT_DAT) = '1' then
                    idx_sel := slv2uint(wdata(I3CIDX_MSB downto I3CIDX_LSB));
                    dat_idx <= idx_sel;
                    if idx_sel < 4 then
                        dat_evalid(idx_sel)    <= wdata(I3CEVALID_LSB);
                        dat_dynaddr(idx_sel)   <= wdata(I3CDYNADDR_MSB downto I3CDYNADDR_LSB);
                        dat_dynvalid(idx_sel)  <= wdata(I3CDYNVALID_LSB);
                        dat_stataddr(idx_sel)  <= wdata(I3CSTATADDR_MSB downto I3CSTATADDR_LSB);
                        dat_statvalid(idx_sel) <= wdata(I3CSTATVALID_LSB);
                    end if;
                elsif acc_s(SLOT_DATPID) = '1' and dat_idx < 4 then
                    dat_pid(dat_idx)(31 downto 0) <= wdata;
                elsif acc_s(SLOT_DATINFO) = '1' and dat_idx < 4 then
                    dat_pid(dat_idx)(47 downto 32) <= wdata(15 downto 0);
                    dat_bcr(dat_idx)               <= wdata(23 downto 16);
                    dat_dcr(dat_idx)               <= wdata(31 downto 24);
                end if;
            end if;

            -- Store what the framer learned about the device
            if hs_req_q(HS_DAT) = '1' and hs_ack = '0' then
                dat_dynvalid(daa_cap_idx) <= '1';
                if t_daarun = '1' then
                    dat_pid(daa_cap_idx)    <= daa_acc(63 downto 16);
                    dat_bcr(daa_cap_idx)    <= daa_acc(15 downto 8);
                    dat_dcr(daa_cap_idx)    <= daa_acc(7 downto 0);
                    dat_evalid(daa_cap_idx) <= '1';
                end if;
            end if;
        end if;
    end process;

    -- === Baud clock ===
    -- both gates take the inverted clk so clk_baud rises half a cycle away from the levels it samples
    en_clk_baud_src <= q_en and (busy or i3c_launch or ibi_req_s2);

    -- Clock for the baud counter
    cg_clk_baud_src: entity work.ClkGate
        port map (
            ClkIn  => not clk,
            En     => en_clk_baud_src,
            ClkOut => clk_baud_src
        );

    -- Push-pull or open-drain rate
    baud_reload <= t_ppbr when pp_rate = '1' else t_odbr;

    -- Baud counter
    baud_cntr_proc: process(
        clk_baud_src,
        resetn,
        q_en,
        busy)
    begin
        if resetn = '0' or q_en = '0' or busy = '0' then
            baud_counter <= (others => '0');
        elsif rising_edge(clk_baud_src) then
            if baud_counter = "00000000" then
                baud_counter <= baud_reload;
            else
                baud_counter <= std_logic_vector(unsigned(baud_counter) - 1);
            end if;
        end if;
    end process;

    -- Framer clock, one pulse per quarter bit
    en_clk_baud <= '1' when baud_counter = "00000000" and en_clk_baud_src = '1' else '0';

    cg_clk_baud: entity work.ClkGate
        port map (
            ClkIn  => not clk,
            En     => en_clk_baud,
            ClkOut => clk_baud
        );

    -- === Framer timing ===
    -- A launched transfer goes before an in-band interrupt
    start_xfer <= bool2sl(ph = P_IDLE) and i3c_launch;
    start_ibi  <= bool2sl(ph = P_IDLE) and ibi_req_s2 and not i3c_launch;

    -- Phases that send or receive a whole byte
    with ph select tx_bits <=
        '1' when P_ADDR | P_WDATA | P_CCCOP | P_DAA_HDR | P_DAA_ASSIGN | P_DASA_HDR | P_DASA_DATA,
        '0' when others;

    with ph select rx_bits <=
        '1' when P_RDATA | P_IBI_HDR | P_IBI_MDB,
        '0' when others;

    -- The register side has answered the handshake
    hs_done <= or_reduct(hs_req) and hs_ack_q(0);

    -- Last quarter of a bit, and last step of a phase, which for a byte is the end of its last bit
    bit_end <= bool2sl(sub = 3);

    with ph select phase_end <=
        start_xfer or start_ibi           when P_IDLE,
        bool2sl(sub = 1)                  when P_START,
        tx_arm                            when P_WLOAD,
        hs_done                           when P_RWAIT | P_DAA_CAPTURE | P_IBI_CAPTURE,
        bit_end and bool2sl(daa_bit = 63) when P_DAA_ARB,
        '1'                               when P_DONE,
        arb_lost or (bit_end and (bool2sl(bitno = 7) or not (tx_bits or rx_bits))) when others;

    -- First header byte and end of the data
    cmd_7e    <= cmd_q(I3CCCC_LSB) or cmd_q(I3CDAARUN_LSB) or cmd_q(I3CDASA_LSB);
    hdr_byte  <= x"FC" when cmd_7e = '1' else cmd_q(I3CADDR_MSB downto I3CADDR_LSB) & cmd_q(I3CRNW_LSB);
    last_byte <= bool2sl(dbyte = t_dlen - 1);

    -- An address assignment of either kind
    t_daa <= t_daarun or t_dasa;

    -- Another device pulls SDA low while the header sends a one
    arb_lost <= bool2sl(ph = P_ADDR and sub = 2 and shift(7) = '1' and SDA_IN = '0');

    -- === Transfer settings and received data ===
    -- the transfer's settings, frozen as it leaves P_IDLE; an in-band interrupt runs in I3C mode with open-drain data
    launch_proc: process(clk_baud)
    begin
        if rising_edge(clk_baud) and live = '1' then
            if start_xfer = '1' or start_ibi = '1' then
                t_busmode <= cr_q(I3CBUSMODE_LSB) and i3c_launch;
                t_ppdata  <= cr_q(I3CSDAPP_LSB) and not cr_q(I3CBUSMODE_LSB) and i3c_launch;
                t_odbr    <= cr_q(I3CODBR_MSB downto I3CODBR_LSB);
                t_ppbr    <= cr_q(I3CPPBR_MSB downto I3CPPBR_LSB);
            end if;
            if start_xfer = '1' then
                t_addr   <= cmd_q(I3CADDR_MSB downto I3CADDR_LSB);
                t_rnw    <= cmd_q(I3CRNW_LSB);
                t_stopen <= cmd_q(I3CSTOPEN_LSB);
                t_dlen   <= slv2uint(cmd_q(I3CDLEN_MSB downto I3CDLEN_LSB));
                t_ccc    <= cmd_q(I3CCCC_LSB);
                t_cccdir <= cmd_q(I3CCCCDIR_LSB);
                t_daarun <= cmd_q(I3CDAARUN_LSB);
                t_dasa   <= cmd_q(I3CDASA_LSB);
                t_cccop  <= cmd_q(I3CCCCOP_MSB downto I3CCCCOP_LSB);
            end if;
        end if;
    end process;

    -- Shifts in read data
    rx_proc: process(resetn, clk_baud)
    begin
        if rising_edge(clk_baud) and live = '1' then
            if ph = P_RDATA and sub = 2 then
                rx_acc <= rx_acc(6 downto 0) & bool2sl(SDA_IN /= '0');
            elsif ph = P_RDATA and phase_end = '1' then
                I3CxRX <= rx_acc;
            end if;
        end if;

        if resetn = '0' then
            I3CxRX <= (others => '0');
        end if;
    end process;

    -- Samples the acknowledge bit and the target's end of a read
    sample_proc: process(
        resetn,
        clk_baud,
        q_en)
    begin
        if resetn = '0' or q_en = '0' then
            ack_r <= '0';
            eod   <= '0';
        elsif rising_edge(clk_baud) then
            if sub = 2 and (ph = P_ACK or ph = P_DAA_HDR_ACK or ph = P_DAA_ASSIGN_ACK or ph = P_DASA_HDR_ACK) then
                ack_r <= SDA_IN;
            end if;

            if start_xfer = '1' then
                eod <= '0';
            elsif ph = P_RDATA_T and sub = 2 and last_byte = '0' and t_busmode = '0' and SDA_IN = '0' then
                eod <= '1';
            end if;
        end if;
    end process;

    -- Shifts in a device's ID and picks its table entry
    daa_proc: process(
        resetn,
        clk_baud,
        q_en)
    begin
        if resetn = '0' or q_en = '0' then
            daa_bit     <= 0;
            daa_cap_idx <= 0;
        elsif rising_edge(clk_baud) then
            if phase_end = '1' and next_ph = P_DAA_ARB then
                daa_bit <= 0;
                daa_acc <= (others => '0');
            elsif ph = P_DAA_ARB and sub = 2 then
                daa_acc <= daa_acc(62 downto 0) & bool2sl(SDA_IN /= '0');
            elsif ph = P_DAA_ARB and bit_end = '1' then
                daa_bit <= (daa_bit + 1) mod 64;
                if phase_end = '1' then
                    daa_cap_idx <= daa_free_idx;
                end if;
            elsif ph = P_DASA_HDR_ACK and bit_end = '1' and ack_r = '0' then
                daa_cap_idx <= dasa_idx;
            end if;
        end if;
    end process;

    -- An unread IBI is kept: the next one is NACKed until I3CIBIP is clear, and its device tries again.
    ibip_d(0) <= ibip_flag;
    u_sync_ibip_flag : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => ibip_d,
            q      => ibip_q
        );

    -- Shifts in the address and data byte of an in-band interrupt
    ibi_rx_proc: process(
        resetn,
        clk_baud,
        q_en)
    begin
        if resetn = '0' or q_en = '0' then
            t_ibien      <= '0';
            ibi_acc      <= (others => '0');
            ibi_mdb_acc  <= (others => '0');
            ibi_addr_cap <= (others => '0');
        elsif rising_edge(clk_baud) then
            if start_ibi = '1' then
                t_ibien     <= cr_q(I3CIBIEN_LSB) and not ibip_q(0);
                ibi_acc     <= (others => '0');
                ibi_mdb_acc <= (others => '0');
            elsif ph = P_IBI_HDR and sub = 2 then
                ibi_acc <= ibi_acc(6 downto 0) & bool2sl(SDA_IN /= '0');
            elsif ph = P_IBI_HDR and phase_end = '1' then
                -- A device without a table entry is refused
                t_ibien      <= t_ibien and or_reduct(ibi_hit);
                ibi_addr_cap <= ibi_acc(7 downto 1);
            elsif ph = P_IBI_MDB and sub = 2 then
                ibi_mdb_acc <= ibi_mdb_acc(6 downto 0) & bool2sl(SDA_IN /= '0');
            end if;
        end if;
    end process;

    -- In-band interrupt result for software
    ibi_result_proc: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            ibip_flag   <= '0';
            ibi_valid   <= '0';
            ibi_hasdata <= '0';
            ibi_acked   <= '0';
            ibi_addr    <= (others => '0');
            ibi_mdb     <= (others => '0');
        elsif rising_edge(ClkMem) then
            if sr_clr(I3CIBIP_LSB) = '1' then
                ibip_flag   <= '0';
                ibi_valid   <= '0';
                ibi_hasdata <= '0';
                ibi_acked   <= '0';
                ibi_addr    <= (others => '0');
                ibi_mdb     <= (others => '0');
            elsif hs_req_q(HS_IBI) = '1' and hs_ack = '0' and q_en = '1' then
                ibip_flag   <= '1';
                ibi_valid   <= '1';
                ibi_hasdata <= ibi_bcr2;
                ibi_acked   <= '1';
                ibi_addr    <= ibi_addr_cap;
                ibi_mdb     <= ibi_mdb_acc;
            end if;
        end if;
    end process;

    -- === SCL and SDA ===
    -- Splits each bit into quarter steps and drives SCL: low, high, high, low
    bit_proc: process(
        resetn,
        clk_baud,
        q_en)
    begin
        if resetn = '0' or q_en = '0' then
            sub   <= 0;
            scl_r <= '1';
        elsif rising_edge(clk_baud) then
            case ph is
                when P_IDLE | P_DONE =>
                    scl_r <= '1';
                    sub   <= 0;

                when P_START =>
                    scl_r <= bool2sl(sub = 0);
                    sub   <= (sub + 1) mod 2;

                -- SCL stays low while the framer waits
                when P_WLOAD | P_RWAIT | P_DAA_CAPTURE | P_IBI_CAPTURE =>
                    scl_r <= '0';
                    sub   <= 0;

                -- STOP ends with SCL high
                when others =>
                    scl_r <= bool2sl(sub = 1 or sub = 2 or (sub = 3 and ph = P_STOP));
                    sub   <= (sub + 1) mod 4;
                    if arb_lost = '1' then
                        sub <= 0;
                    end if;
            end case;
        end if;
    end process;

    -- Drives SDA, which changes only in the first and third quarter of a bit
    sda_proc: process(
        resetn,
        clk_baud,
        q_en)

        -- Lets go of SDA
        procedure release_sda is
        begin
            sda_release <= '1';
            sda_pp      <= '0';
        end procedure;

        -- Drives SDA, open-drain or push-pull
        procedure drive_sda(
            d  : std_logic;
            pp : std_logic) is
        begin
            sda_release <= '0';
            sda_pp      <= pp;
            sda_drv     <= d;
        end procedure;
    begin
        if resetn = '0' or q_en = '0' then
            sda_release <= '1';
            sda_pp      <= '0';
            sda_drv     <= '1';
        elsif rising_edge(clk_baud) then
            if sub = 0 then
                case ph is
                    when P_START | P_STOP =>
                        drive_sda('0', '0');

                    -- Bits and parity that the controller sends
                    when P_ADDR | P_DAA_HDR | P_DASA_HDR =>
                        drive_sda(shift(7), '0');

                    when P_CCCOP | P_DAA_ASSIGN | P_DASA_DATA =>
                        drive_sda(shift(7), '1');

                    when P_WDATA =>
                        drive_sda(shift(7), not t_busmode);

                    when P_CCCOP_T | P_DASA_DATA_T =>
                        drive_sda(wt_parity, '1');

                    when P_WDATA_T =>
                        if t_busmode = '0' then
                            drive_sda(wt_parity, '1');
                        else
                            release_sda;
                        end if;

                    -- I3C pulls T low to end the read; I2C pulls ACK low to ask for another byte.
                    when P_RDATA_T =>
                        if last_byte /= t_busmode then
                            drive_sda('0', not t_busmode);
                        else
                            release_sda;
                        end if;

                    -- Acknowledges the interrupt, and holds that until its result is stored
                    when P_IBI_ACK =>
                        if t_ibien = '1' then
                            drive_sda('0', '0');
                        else
                            release_sda;
                        end if;

                    when P_IBI_CAPTURE =>
                        null;

                    -- The other device drives, or nobody does
                    when others =>
                        release_sda;
                end case;
            elsif sub = 2 then
                case ph is
                    when P_RESTART | P_DAA_RESTART | P_DASA_RESTART =>
                        drive_sda('0', '0');

                    when P_STOP =>
                        release_sda;

                    when others =>
                        null;
                end case;
            end if;
        end if;
    end process;

    -- === Framer phases ===
    -- Decides what follows each phase; the results count only while phase_end is high
    next_ph_proc: process(all)

        -- Sends a byte in a later phase
        procedure send(
            b   : std_logic_vector(7 downto 0);
            nxt : ph_t) is
        begin
            loads_byte <= '1';
            load_byte  <= b;
            next_ph    <= nxt;
        end procedure;

        -- Starts the data bytes, or ends a transfer without data
        procedure start_data(
            len : natural;
            nxt : ph_t) is
        begin
            starts_data <= '1';
            if len = 0 then
                ends_xfer <= '1';
            else
                next_ph <= nxt;
            end if;
        end procedure;

        -- Ends an address assignment and its transfer
        procedure finish_daa is
        begin
            ends_daa  <= '1';
            ends_xfer <= '1';
        end procedure;

        -- Goes on with an address assignment, or ends it
        procedure go_on_daa(
            ok  : boolean;
            nxt : ph_t) is
        begin
            if ok then
                next_ph <= nxt;
            else
                finish_daa;
            end if;
        end procedure;
    begin
        loads_byte  <= '0';
        load_byte   <= (others => '0');
        starts_data <= '0';
        ends_xfer   <= '0';
        ends_daa    <= '0';
        refused     <= '0';

        -- Where a transfer that ends goes; a branch that goes on sets its own phase
        next_ph <= P_DONE;
        if t_stopen = '1' then
            next_ph <= P_STOP;
        end if;

        case ph is
            when P_IDLE =>
                if i3c_launch = '0' then
                    next_ph <= P_IBI_HDR;
                elsif cmd_q(I3CREPSTART_LSB) = '1' then
                    send(hdr_byte, P_RESTART);
                else
                    send(hdr_byte, P_START);
                end if;

            -- Header
            when P_START | P_RESTART => next_ph <= P_ADDR;
            when P_ADDR =>
                next_ph <= P_ACK;
                if arb_lost = '1' then
                    next_ph   <= P_DONE;
                    ends_xfer <= '1';
                    ends_daa  <= t_daa;
                end if;
            when P_ACK =>
                if ack_r /= '0' then
                    refused   <= '1';
                    ends_xfer <= '1';
                    ends_daa  <= t_daa;
                elsif in_ccc_hdr = '1' then
                    send(t_cccop, P_CCCOP);
                elsif t_rnw = '1' then
                    start_data(t_dlen, P_RDATA);
                else
                    start_data(t_dlen, P_WLOAD);
                end if;

            -- Common command code
            when P_CCCOP => next_ph <= P_CCCOP_T;
            when P_CCCOP_T =>
                if t_daarun = '1' then
                    go_on_daa(daa_has_free = '1', P_DAA_RESTART);
                elsif t_dasa = '1' and dasa_match = '1' then
                    send(t_addr & '0', P_DASA_RESTART);
                elsif t_dasa = '1' then
                    refused <= '1';
                    finish_daa;
                elsif t_cccdir = '1' then
                    send(t_addr & t_rnw, P_RESTART);
                else
                    start_data(t_dlen, P_WLOAD);
                end if;

            -- Data bytes, until the last one or until the target has no more to read
            when P_WLOAD => send(regs_q(SLOT_TX)(I3CTX_MSB downto I3CTX_LSB), P_WDATA);
            when P_WDATA => next_ph <= P_WDATA_T;
            when P_RWAIT => next_ph <= P_RDATA;
            when P_RDATA => next_ph <= P_RDATA_T;
            when P_WDATA_T | P_RDATA_T =>
                if last_byte = '1' or eod = '1' then
                    ends_xfer <= '1';
                elsif ph = P_WDATA_T then
                    next_ph <= P_WLOAD;
                else
                    next_ph <= P_RWAIT;
                end if;

            -- Address assignment by ID. A target that ACKs the header drives its ID next, and a 0 there would block
            -- the STOP, so a round starts only while the table has a free entry.
            when P_DAA_RESTART    => send(x"FD", P_DAA_HDR);
            when P_DAA_HDR        => next_ph <= P_DAA_HDR_ACK;
            when P_DAA_HDR_ACK    => go_on_daa(ack_r = '0' and daa_has_free = '1', P_DAA_ARB);
            when P_DAA_ARB        => send(daa_assign_addr & daa_addr_parity, P_DAA_ASSIGN);
            when P_DAA_ASSIGN     => next_ph <= P_DAA_ASSIGN_ACK;
            when P_DAA_ASSIGN_ACK =>
                refused <= bool2sl(ack_r /= '0');
                go_on_daa(ack_r = '0', P_DAA_CAPTURE);

            -- Table update, shared by both kinds of assignment
            when P_DAA_CAPTURE =>
                if t_daarun = '1' then
                    go_on_daa(daa_has_free = '1', P_DAA_RESTART);
                else
                    next_ph <= P_DASA_DATA;
                end if;

            -- Address assignment by static address
            when P_DASA_RESTART => next_ph <= P_DASA_HDR;
            when P_DASA_HDR     => next_ph <= P_DASA_HDR_ACK;
            when P_DASA_HDR_ACK =>
                if ack_r = '0' then
                    send(dat_dynaddr(dasa_idx) & '0', P_DAA_CAPTURE);
                else
                    refused <= '1';
                    finish_daa;
                end if;
            when P_DASA_DATA   => next_ph <= P_DASA_DATA_T;
            when P_DASA_DATA_T => finish_daa;

            -- In-band interrupt
            when P_IBI_HDR => next_ph <= P_IBI_ACK;
            when P_IBI_ACK =>
                if t_ibien = '0' then
                    next_ph <= P_STOP;
                elsif ibi_bcr2 = '1' then
                    next_ph <= P_IBI_MDB;
                else
                    next_ph <= P_IBI_CAPTURE;
                end if;
            when P_IBI_MDB     => next_ph <= P_IBI_MDB_T;
            when P_IBI_MDB_T   => next_ph <= P_IBI_CAPTURE;
            when P_IBI_CAPTURE => next_ph <= P_STOP;

            when P_STOP => next_ph <= P_DONE;
            when P_DONE => next_ph <= P_IDLE;
        end case;
    end process;

    -- Moves through the phases and counts bits and data bytes
    ph_proc: process(
        resetn,
        clk_baud,
        q_en)
    begin
        if resetn = '0' or q_en = '0' then
            ph         <= P_IDLE;
            bitno      <= 0;
            dbyte      <= 0;
            pp_rate    <= '0';
            in_ccc_hdr <= '0';
        elsif rising_edge(clk_baud) then
            if tx_bits = '1' or rx_bits = '1' then
                if bit_end = '1' then
                    bitno <= (bitno + 1) mod 8;
                end if;
            elsif ph = P_IDLE then
                bitno      <= 0;
                pp_rate    <= '0';
                in_ccc_hdr <= cmd_7e;
            end if;

            if phase_end = '1' then
                ph <= next_ph;

                if next_ph = P_CCCOP then
                    in_ccc_hdr <= '0';
                end if;

                if starts_data = '1' then
                    dbyte   <= 0;
                    pp_rate <= t_ppdata;
                elsif (ph = P_WDATA_T or ph = P_RDATA_T) and ends_xfer = '0' then
                    dbyte <= dbyte + 1;
                end if;
            end if;
        end if;
    end process;

    -- Shifts out the byte being sent, and keeps a copy for its parity
    tx_proc: process(clk_baud)
    begin
        if rising_edge(clk_baud) and live = '1' then
            if phase_end = '1' and loads_byte = '1' then
                shift   <= load_byte;
                tx_byte <= load_byte;
            elsif tx_bits = '1' and bit_end = '1' then
                shift <= shift(6 downto 0) & '0';
            end if;
        end if;
    end process;

    -- Busy levels and handshake requests
    busy_proc: process(
        resetn,
        clk_baud,
        q_en)
    begin
        if resetn = '0' or q_en = '0' then
            busy        <= '0';
            launch_run  <= '0';
            clr_ibi_req <= '0';
            hs_req      <= "000";
        elsif rising_edge(clk_baud) then
            clr_ibi_req <= start_xfer or start_ibi;

            if ph = P_DONE then
                busy       <= '0';
                launch_run <= '0';
            elsif ph = P_IDLE then
                busy       <= start_xfer or start_ibi;
                launch_run <= start_xfer;
            end if;

            hs_req(HS_RX)  <= bool2sl(ph = P_RWAIT) and not hs_ack_q(0);
            hs_req(HS_DAT) <= bool2sl(ph = P_DAA_CAPTURE) and not hs_ack_q(0);
            hs_req(HS_IBI) <= bool2sl(ph = P_IBI_CAPTURE) and not hs_ack_q(0);
        end if;
    end process;

    -- Events for the status flags
    evt_new(I3CTCIF_LSB)    <= phase_end and ends_xfer;
    evt_new(I3CDAADONE_LSB) <= phase_end and ends_daa;
    evt_new(I3CDAAFULL_LSB) <= phase_end and t_daarun and bool2sl(ph = P_DAA_CAPTURE);
    evt_new(I3CRXFULL_LSB)  <= phase_end and bool2sl(ph = P_RDATA);
    evt_new(I3CEODF_LSB)    <= phase_end and bool2sl(ph = P_RDATA_T) and eod;
    evt_new(I3CARBLOST_LSB) <= arb_lost;

    -- A legacy target may also refuse a data byte
    evt_new(I3CANACK_LSB) <= (phase_end and refused) or
                             bool2sl(ph = P_WDATA_T and sub = 2 and t_busmode = '1' and SDA_IN /= '0');

    -- Not in P_WLOAD: ClkMem must see tx_done before software can answer I3CTXEIF.
    evt_new(I3CTXEIF_LSB) <= bool2sl(ph = P_WDATA and sub = 0 and bitno = 0);

    -- Toggles for the register clock; they keep their levels while the block is off
    toggle_proc: process(resetn, clk_baud)
    begin
        if resetn = '0' then
            launch_done <= '0';
            tx_done     <= '0';
            evt_tgl     <= (others => '0');
        elsif rising_edge(clk_baud) and q_en = '1' then
            evt_tgl <= evt_tgl xor evt_new;
            if start_xfer = '1' then
                launch_done <= not launch_done;
            end if;
            if ph = P_WLOAD and tx_arm = '1' then
                tx_done <= not tx_done;
            end if;
        end if;
    end process;

    -- === Pins and interrupts ===
    -- Synchronizes the pins
    pin_sync_d <= SDA_IN & SCL_IN;

    u_sync_i3c_pins : entity work.sync
        generic map (
            WIDTH   => 2,
            DEPTH   => 2,
            RST_VAL => "11"
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => pin_sync_d,
            q      => pin_sync_q
        );

    sda_s <= pin_sync_q(1);
    scl_s <= pin_sync_q(0);

    -- Previous pin levels for the START detector
    pin_edge_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            sda_sd <= '1';
            scl_sd <= '1';
        elsif rising_edge(clk) then
            sda_sd <= sda_s;
            scl_sd <= scl_s;
        end if;
    end process;

    -- START needs SCL high in both samples
    start_det <= not sda_s and sda_sd and scl_s and scl_sd;

    -- Requests the framer when a device pulls a START on an idle bus
    ibi_sensor: process(
        resetn,
        clr_ibi_req,
        clk)
    begin
        if resetn = '0' or clr_ibi_req = '1' then
            ibi_req_s2 <= '0';
        elsif rising_edge(clk) then
            -- With a slow divider a target may answer the STOP before the framer is back in P_IDLE.
            if start_det = '1' and q_en = '1' and (busy = '0' or ph = P_DONE or (ph = P_STOP and sub = 3)) then
                ibi_req_s2 <= '1';
            end if;
        end if;
    end process;

    -- Pin drivers
    SDA_OUT <= sda_drv;
    SDA_DIR <= '0' when sda_release = '1' else
               '1' when sda_pp = '1' else
               not sda_drv;
    SCL_OUT <= '0' when t_busmode = '1' else scl_r;
    SCL_DIR <= not scl_r when t_busmode = '1' else '1';

    -- Interrupts
    irq_tc   <= sr_flags(I3CTCIF_LSB)    and cr_q(I3CTCIE_LSB);
    irq_rxf  <= sr_flags(I3CRXFULL_LSB)  and cr_q(I3CRXFIE_LSB);
    irq_txe  <= sr_flags(I3CTXEIF_LSB)   and cr_q(I3CTXEIE_LSB);
    irq_nack <= sr_flags(I3CANACK_LSB)   and cr_q(I3CERRIE_LSB);
    irq_eod  <= sr_flags(I3CEODF_LSB)    and cr_q(I3CERRIE_LSB);
    irq_arb  <= sr_flags(I3CARBLOST_LSB) and cr_q(I3CERRIE_LSB);
    irq_daa  <= sr_flags(I3CDAADONE_LSB) and cr_q(I3CDAAIE_LSB);
    irq_ibi  <= ibip_flag                and cr_q(I3CIBIIE_LSB);

end behavioral;
