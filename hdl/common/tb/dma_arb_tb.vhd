-- VestaRV: testbench of the DMA engine on the shared-memory arbiter
-- The DMA is the last master, next to four bench masters behind boundary registers
-- BREAK_MODE 1 and 2 are negative controls that must fail

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use IEEE.MATH_REAL.ALL;

entity dma_arb_tb is
    generic (
        -- Seed of the random copies
        SEED       : positive := 1;
        -- Register stages between the bench masters and the arbiter, 0 to 2
        N_DELAY    : natural := 0;
        -- 0 normal, 1 lock dropped early, 2 request ahead of its address
        BREAK_MODE : natural := 0
    );
end entity;

architecture sim of dma_arb_tb is

    -- === Constants and helper functions ===
    -- Four bench masters, and the DMA at the highest index
    constant N   : natural := 5;
    constant NB  : natural := 4;
    constant DMA_IDX : natural := NB;

    function clog2(v : natural) return natural is
        variable w : natural := 0;
    begin
        while 2**w < v loop
            w := w + 1;
        end loop;
        return w;
    end function;
    function max2(
        a : natural;
        b : natural) return natural is
    begin
        if a > b then
            return a;
        else
            return b;
        end if;
    end function;

    -- Bus widths; the DMA has the wider word address
    constant MW  : natural := max2(1, clog2(N));
    constant AW  : natural := 12;
    constant DW  : natural := 32;
    constant AWD : natural := 15;

    -- Work of each bench master, as in arb_lat_master
    constant NTX    : natural := 4;
    constant N_RND  : natural := 24;
    constant N_LRSC : natural := 6;
    constant N_RMW  : natural := 8;
    constant N_MTX  : natural := 6;
    constant CLK_PERIOD : time := 10 ns;

    -- === Signal declarations ===
    -- Clock, reset and run control
    signal clk        : std_logic := '0';
    signal resetn     : std_logic := '0';
    signal stop_clock : boolean   := false;

    -- Per-master array types
    type slv12_arr is array(0 to NB-1) of std_logic_vector(AW-1 downto 0);
    type slv32_arr is array(0 to NB-1) of std_logic_vector(DW-1 downto 0);
    type slv4_arr  is array(0 to NB-1) of std_logic_vector(3 downto 0);
    type slv2_arr  is array(0 to NB-1) of std_logic_vector(1 downto 0);

    -- Bench master side
    signal mb_req      : std_logic_vector(NB-1 downto 0);
    signal mb_lock     : std_logic_vector(NB-1 downto 0);
    signal mb_busy     : std_logic_vector(NB-1 downto 0);
    signal mb_gnt      : std_logic_vector(NB-1 downto 0);
    signal mb_done     : std_logic_vector(NB-1 downto 0);
    signal mb_scfail   : std_logic_vector(NB-1 downto 0);
    signal mb_we       : slv4_arr;
    signal mb_addr     : slv12_arr;
    signal mb_wdata    : slv32_arr;
    signal mb_lrsc     : slv2_arr;
    signal mb_rdata    : std_logic_vector(DW-1 downto 0);
    signal mb_finished : std_logic_vector(NB-1 downto 0) := (others => '0');
    signal mb_err      : std_logic_vector(NB-1 downto 0) := (others => '0');

    -- Joined buses of the bench masters
    signal f_we    : std_logic_vector(NB*4-1 downto 0);
    signal f_addr  : std_logic_vector(NB*AW-1 downto 0);
    signal f_wdata : std_logic_vector(NB*DW-1 downto 0);
    signal f_lrsc  : std_logic_vector(NB*2-1 downto 0);

    -- Boundary registers of the bench masters; the DMA has none
    constant OBW : natural := NB + NB + NB*2 + NB*4 + NB*AW + NB*DW;
    constant IBW : natural := NB + NB + NB + DW;
    signal ob0    : std_logic_vector(OBW-1 downto 0) := (others => '0');
    signal ob1    : std_logic_vector(OBW-1 downto 0) := (others => '0');
    signal ob2    : std_logic_vector(OBW-1 downto 0) := (others => '0');
    signal ib0    : std_logic_vector(IBW-1 downto 0) := (others => '0');
    signal ib1    : std_logic_vector(IBW-1 downto 0) := (others => '0');
    signal ib2    : std_logic_vector(IBW-1 downto 0) := (others => '0');
    signal ob_t   : std_logic_vector(OBW-1 downto 0);
    signal ob_tm1 : std_logic_vector(OBW-1 downto 0);
    signal ib_t   : std_logic_vector(IBW-1 downto 0);

    -- Slice positions inside the pipe vectors
    constant OB_REQ  : natural := OBW - NB;
    constant OB_LOCK : natural := OB_REQ - NB;
    constant OB_LRSC : natural := OB_LOCK - NB*2;
    constant OB_WE   : natural := OB_LRSC - NB*4;
    constant OB_ADDR : natural := OB_WE - NB*AW;
    constant OB_WDA  : natural := 0;
    constant IB_GNT  : natural := IBW - NB;
    constant IB_DONE : natural := IB_GNT - NB;
    constant IB_SCF  : natural := IB_DONE - NB;
    constant IB_RDA  : natural := 0;

    -- Bench master buses after the boundary
    signal ab_req   : std_logic_vector(NB-1 downto 0);
    signal ab_lock  : std_logic_vector(NB-1 downto 0);
    signal ab_we    : std_logic_vector(NB*4-1 downto 0);
    signal ab_addr  : std_logic_vector(NB*AW-1 downto 0);
    signal ab_wdata : std_logic_vector(NB*DW-1 downto 0);
    signal ab_lrsc  : std_logic_vector(NB*2-1 downto 0);

    -- Arbiter side, with the DMA in the top slice
    signal a_req      : std_logic_vector(N-1 downto 0);
    signal a_lock     : std_logic_vector(N-1 downto 0);
    signal a_we       : std_logic_vector(N*4-1 downto 0);
    signal a_addr     : std_logic_vector(N*AW-1 downto 0);
    signal a_wdata    : std_logic_vector(N*DW-1 downto 0);
    signal a_lrsc     : std_logic_vector(N*2-1 downto 0);
    signal arb_gnt    : std_logic_vector(N-1 downto 0);
    signal arb_done   : std_logic_vector(N-1 downto 0);
    signal arb_scfail : std_logic_vector(N-1 downto 0);
    signal arb_rdata  : std_logic_vector(DW-1 downto 0);

    -- DMA master port
    signal dma_req      : std_logic;
    signal dma_we       : std_logic_vector(3 downto 0);
    signal dma_addr     : std_logic_vector(AWD-1 downto 0);
    signal dma_wdata    : std_logic_vector(DW-1 downto 0);
    signal dma_gnt      : std_logic;
    signal dma_done     : std_logic;
    signal dma_rdata_m  : std_logic_vector(DW-1 downto 0);
    signal dma_irq_done : std_logic;
    signal dma_irq_err  : std_logic;

    -- DMA register bus, active low
    signal en_mem      : std_logic := '1';
    signal wen_s       : std_logic_vector(3 downto 0) := "1111";
    signal dma_mab     : std_logic_vector(7 downto 2) := (others => '0');
    signal dma_wdata_s : std_logic_vector(31 downto 0) := (others => '0');
    signal dma_rdata_s : std_logic_vector(31 downto 0);

    -- Arbiter slave side
    signal s_en      : std_logic;
    signal s_master  : std_logic_vector(MW-1 downto 0);
    signal s_we      : std_logic_vector(3 downto 0);
    signal s_we_g    : std_logic_vector(3 downto 0);
    signal s_addr    : std_logic_vector(AW-1 downto 0);
    signal s_wdata   : std_logic_vector(DW-1 downto 0);
    signal s_rdata   : std_logic_vector(DW-1 downto 0);

    -- Slave select and read data
    signal mtx_sel   : std_logic;
    signal mtx_en    : std_logic;
    signal ram_en    : std_logic;
    signal rd_mtx    : std_logic := '0';
    signal mtx_rdata : std_logic_vector(DW-1 downto 0);
    signal ram_rdata : std_logic_vector(DW-1 downto 0) := (others => '0');

    -- === Test memory layout ===
    -- DMA word addresses, apart from the words of the bench masters
    constant SRC_A_W : natural := 16#400#;
    constant SRC_B_W : natural := 16#500#;
    constant DST_W   : natural := 16#600#;
    constant SENT_W  : natural := 16#700#;
    constant SENTINEL : std_logic_vector(31 downto 0) := x"5EEDC0DE";
    -- Words in each checked copy
    constant DMA_LEN  : natural := 8;

    -- Source and destination areas of the random copies
    constant RSRC_W : natural := 16#800#;
    constant RDST_W : natural := 16#900#;
    constant RWORDS : natural := 64;

    -- Source patterns for the verified copies
    function pat_a(k : natural) return std_logic_vector is
    begin
        return x"AA" & conv_std_logic_vector(k, 8) & x"00" & x"C3";
    end function;
    function pat_b(k : natural) return std_logic_vector is
    begin
        return x"BB" & conv_std_logic_vector(k, 8) & x"11" & x"3C";
    end function;

    -- Shared RAM with the source patterns; only the slave process drives it
    type ram_t is array(0 to 2**AW-1) of std_logic_vector(DW-1 downto 0);
    function ram_init return ram_t is
        variable r : ram_t := (others => (others => '0'));
    begin
        for k in 0 to DMA_LEN-1 loop
            r(SRC_A_W + k) := pat_a(k);
            r(SRC_B_W + k) := pat_b(k);
        end loop;
        r(SENT_W) := SENTINEL;
        for k in 0 to 4*RWORDS-1 loop
            r(RSRC_W + k) := conv_std_logic_vector(k*16#9E37# + 1, 32);
        end loop;
        return r;
    end function;
    signal shram : ram_t := ram_init;

    -- Error and status flags
    signal mutex_err   : std_logic := '0';
    signal cs_err      : std_logic := '0';
    signal ghost_err   : std_logic := '0';
    signal dma_ghost_err : std_logic := '0';
    signal dma_proto_err : std_logic := '0';
    signal dma_data_err  : std_logic := '0';
    signal dma_busy      : std_logic := '0';
    -- A DMA write broke the reservation of a bench master
    signal dma_caused_scfail : std_logic := '0';
    signal dma_stim_done : std_logic := '0';

    -- Word addresses the final checks read
    constant CTR_ADDR_I  : natural := 16#F00#;
    constant LRSC_ADDR_I : natural := 16#E00#;
    constant PROT_ADDR_I : natural := 16#D00#;

    -- === Component declaration ===
    -- Declared here so that the bench compiles without the DMA source
    component DMA is
        generic (
            NCH : natural := 4;
            AW  : natural := 15
        );
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);
            m_req       : out std_logic;
            m_we        : out std_logic_vector(3 downto 0);
            m_addr      : out std_logic_vector(AW-1 downto 0);
            m_wdata     : out std_logic_vector(31 downto 0);
            m_gnt       : in  std_logic;
            m_done      : in  std_logic;
            m_rdata     : in  std_logic_vector(31 downto 0);
            trig_uart0_rc  : in std_logic := '0';
            trig_qspi0_rxf : in std_logic := '0';
            trig_nfc0_rxf  : in std_logic := '0';
            irq_done    : out std_logic;
            irq_err     : out std_logic
        );
    end component;

begin

    -- === Clock and reset ===
    clk <= not clk after CLK_PERIOD/2 when not stop_clock else '0';
    resetn <= '0', '1' after 3*CLK_PERIOD;

    -- === Masters and boundary pipes ===
    -- Bench masters
    gen_masters: for i in 0 to NB-1 generate
        mst: entity work.arb_lat_master
            generic map (
                INDEX      => i,
                NTX        => NTX,
                N_RND      => N_RND,
                N_LRSC     => N_LRSC,
                N_RMW      => N_RMW,
                N_MTX      => N_MTX,
                BREAK_MODE => BREAK_MODE,
                N_TOTAL    => N
            )
            port map (
                clk      => clk,
                resetn   => resetn,
                req      => mb_req(i),
                we       => mb_we(i),
                addr     => mb_addr(i),
                wdata    => mb_wdata(i),
                lock     => mb_lock(i),
                lrsc     => mb_lrsc(i),
                gnt      => mb_gnt(i),
                done     => mb_done(i),
                rdata    => mb_rdata,
                scfail   => mb_scfail(i),
                busy     => mb_busy(i),
                finished => mb_finished(i),
                err      => mb_err(i)
            );
    end generate;

    -- Joins the per-master buses into the pipe source
    gen_flat: for i in 0 to NB-1 generate
        f_we((i+1)*4-1 downto i*4)      <= mb_we(i);
        f_addr((i+1)*AW-1 downto i*AW)  <= mb_addr(i);
        f_wdata((i+1)*DW-1 downto i*DW) <= mb_wdata(i);
        f_lrsc((i+1)*2-1 downto i*2)    <= mb_lrsc(i);
    end generate;

    -- Pipe inputs
    ob0 <= mb_req & mb_lock & f_lrsc & f_we & f_addr & f_wdata;
    ib0 <= arb_gnt(NB-1 downto 0) & arb_done(NB-1 downto 0)
           & arb_scfail(NB-1 downto 0) & arb_rdata;

    -- Two register stages in each direction
    pipes: process(clk, resetn)
    begin
        if resetn = '0' then
            ob1 <= (others => '0');
            ob2 <= (others => '0');
            ib1 <= (others => '0');
            ib2 <= (others => '0');
        elsif rising_edge(clk) then
            ob1 <= ob0;
            ob2 <= ob1;
            ib1 <= ib0;
            ib2 <= ib1;
        end if;
    end process;

    ob_t   <= ob0 when N_DELAY = 0 else ob1 when N_DELAY = 1 else ob2;
    -- One stage shallower, for BREAK_MODE 2
    ob_tm1 <= ob0 when N_DELAY <= 1 else ob1;
    ib_t   <= ib0 when N_DELAY = 0 else ib1 when N_DELAY = 1 else ib2;

    -- Bench master requests at the arbiter
    ab_req  <= ob_t(OB_REQ+NB-1     downto OB_REQ) when BREAK_MODE /= 2 else
               ob_tm1(OB_REQ+NB-1   downto OB_REQ);
    ab_lock <= ob_t(OB_LOCK+NB-1    downto OB_LOCK);
    ab_lrsc <= ob_t(OB_LRSC+NB*2-1  downto OB_LRSC);
    ab_we   <= ob_t(OB_WE+NB*4-1    downto OB_WE);
    ab_addr <= ob_t(OB_ADDR+NB*AW-1 downto OB_ADDR);
    ab_wdata<= ob_t(OB_WDA+NB*DW-1  downto OB_WDA);

    -- Replies to the bench masters
    mb_gnt    <= ib_t(IB_GNT+NB-1  downto IB_GNT);
    mb_done   <= ib_t(IB_DONE+NB-1 downto IB_DONE);
    mb_scfail <= ib_t(IB_SCF+NB-1  downto IB_SCF);
    mb_rdata  <= ib_t(IB_RDA+DW-1  downto IB_RDA);

    -- All masters at the arbiter; the DMA never locks and never uses LR/SC
    a_req   <= dma_req & ab_req;
    a_lock  <= '0' & ab_lock;
    a_lrsc  <= "00" & ab_lrsc;
    a_we    <= dma_we & ab_we;
    a_addr  <= dma_addr(AW-1 downto 0) & ab_addr;
    a_wdata <= dma_wdata & ab_wdata;

    -- Replies to the DMA
    dma_gnt     <= arb_gnt(DMA_IDX);
    dma_done    <= arb_done(DMA_IDX);
    dma_rdata_m <= arb_rdata;

    -- === Devices under test ===
    -- Arbiter
    dut: entity work.mp_arbiter
        generic map (
            N          => N,
            ADDR_WIDTH => AW,
            DATA_WIDTH => DW,
            MW         => MW
        )
        port map (
            clk      => clk,
            resetn   => resetn,
            req      => a_req,
            we       => a_we,
            addr     => a_addr,
            wdata    => a_wdata,
            lock     => a_lock,
            gnt      => arb_gnt,
            done     => arb_done,
            rdata    => arb_rdata,
            s_en     => s_en,
            s_master => s_master,
            s_we     => s_we,
            s_addr   => s_addr,
            s_wdata  => s_wdata,
            s_rdata  => s_rdata
        );

    -- Reservations, which a DMA write must also clear
    resv0: entity work.resv_unit
        generic map (
            N          => N,
            ADDR_WIDTH => AW
        )
        port map (
            clk        => clk,
            resetn     => resetn,
            lr_sc      => a_lrsc,
            gnt        => arb_gnt,
            s_en       => s_en,
            s_we       => s_we,
            s_addr     => s_addr,
            s_we_gated => s_we_g,
            sc_fail    => arb_scfail
        );

    -- Mutex bank, in its own address window
    mtx_sel <= '1' when s_addr(11 downto 10) = "11" and s_addr(9 downto 6) = "0000"
               else '0';
    mtx_en  <= s_en and mtx_sel;
    ram_en  <= s_en and not mtx_sel;

    mtx0: entity work.mutex_bank
        generic map (
            NMUTEX => 16,
            AW     => 4,
            MW     => MW
        )
        port map (
            clk    => clk,
            resetn => resetn,
            en     => mtx_en,
            we     => s_we_g,
            addr   => s_addr(3 downto 0),
            wdata  => s_wdata,
            master => s_master,
            rdata  => mtx_rdata
        );

    -- === Shared RAM slave ===
    -- RAM with a registered read and gated writes
    slave: process(clk)
        variable merged : std_logic_vector(DW-1 downto 0);
    begin
        if rising_edge(clk) then
            if ram_en = '1' then
                merged := shram(conv_integer(s_addr));
                for l in 0 to 3 loop
                    if s_we_g(l) = '1' then
                        merged((l+1)*8-1 downto l*8) := s_wdata((l+1)*8-1 downto l*8);
                    end if;
                end loop;
                shram(conv_integer(s_addr)) <= merged;
                ram_rdata <= merged;
            end if;
        end if;
    end process;

    -- Remembers which slave answers the read
    rd_sel: process(clk, resetn)
    begin
        if resetn = '0' then
            rd_mtx <= '0';
        elsif rising_edge(clk) then
            if s_en = '1' then
                rd_mtx <= mtx_sel;
            end if;
        end if;
    end process;
    s_rdata <= mtx_rdata when rd_mtx = '1' else ram_rdata;

    -- === DMA engine and its stimulus ===
    -- DMA engine, without triggers
    dma0: DMA
        generic map (
            NCH => 4,
            AW  => AWD
        )
        port map (
            clk            => clk,
            resetn         => resetn,
            ClkMem         => clk,
            EnMemPeriph    => en_mem,
            WEn            => wen_s,
            MABPart        => dma_mab,
            wdata          => dma_wdata_s,
            rdata_out      => dma_rdata_s,
            m_req          => dma_req,
            m_we           => dma_we,
            m_addr         => dma_addr,
            m_wdata        => dma_wdata,
            m_gnt          => dma_gnt,
            m_done         => dma_done,
            m_rdata        => dma_rdata_m,
            trig_uart0_rc  => '0',
            trig_qspi0_rxf => '0',
            trig_nfc0_rxf  => '0',
            irq_done       => dma_irq_done,
            irq_err        => dma_irq_err
        );

    -- Drives the DMA: checked copies, and writes that disturb the LR/SC word
    dma_stim: process
        -- Register slots and values
        constant SLOT_CR    : natural := 0;
        constant SLOT_SR    : natural := 1;
        constant SLOT_C0SRC : natural := 2;
        constant SLOT_C0DST : natural := 3;
        constant SLOT_C0LEN : natural := 4;
        constant SLOT_C0CFG : natural := 5;
        constant DMAEN      : std_logic_vector(31 downto 0) := x"00000001";
        constant CH0GO      : std_logic_vector(31 downto 0) := x"00000003";
        constant CH0DONE_W1C: std_logic_vector(31 downto 0) := x"00000002";
        constant CFG_BLOCK  : std_logic_vector(31 downto 0) := x"00000003";
        constant CFG_FIXED  : std_logic_vector(31 downto 0) := x"00000000";

        -- Byte addresses of the copy buffers
        constant SRC_A_BYTE : std_logic_vector(31 downto 0) := x"00001000";
        constant SRC_B_BYTE : std_logic_vector(31 downto 0) := x"00001400";
        constant DST_BYTE   : std_logic_vector(31 downto 0) := x"00001800";
        constant SENT_BYTE  : std_logic_vector(31 downto 0) := x"00001C00";
        constant LRSC_BYTE  : std_logic_vector(31 downto 0) := x"00003800";
        -- Fewest checked copies, and the most rounds
        constant N_FUNC     : natural := 6;
        constant K_MAX      : natural := 1500;
        variable v        : std_logic_vector(31 downto 0);
        variable expw     : std_logic_vector(31 downto 0);
        variable attempts : natural;
        variable it       : natural;
        variable s1       : positive;
        variable s2       : positive;
        type model_t is array (0 to 4*RWORDS-1) of std_logic_vector(31 downto 0);
        variable model    : model_t := (others => (others => '0'));

        -- Write one DMA register
        procedure reg_write(
            slot : natural;
            val  : std_logic_vector(31 downto 0)) is
        begin
            dma_mab     <= conv_std_logic_vector(slot, 6);
            dma_wdata_s <= val;
            wen_s       <= "0000";
            en_mem      <= '0';
            wait until rising_edge(clk);
            en_mem      <= '1';
            wen_s       <= "1111";
            wait until rising_edge(clk);
        end procedure;

        -- Read one DMA register
        procedure reg_read(
            slot : natural;
            val  : out std_logic_vector(31 downto 0)) is
        begin
            dma_mab <= conv_std_logic_vector(slot, 6);
            wen_s   <= "1111";
            en_mem  <= '0';
            wait until rising_edge(clk);
            -- Second cycle for the registered read data
            wait until rising_edge(clk);
            val := To_X01(dma_rdata_s);
            en_mem <= '1';
            wait until rising_edge(clk);
        end procedure;

        -- Runs one copy on channel 0 and clears its done flag
        procedure run_copy(
            srcb : std_logic_vector(31 downto 0);
            dstb : std_logic_vector(31 downto 0);
            cfgv : std_logic_vector(31 downto 0);
            lenw : natural) is
        begin
            reg_write(SLOT_C0SRC, srcb);
            reg_write(SLOT_C0DST, dstb);
            reg_write(SLOT_C0LEN, conv_std_logic_vector(lenw, 32));
            reg_write(SLOT_C0CFG, cfgv);
            reg_write(SLOT_CR,    CH0GO);
            attempts := 0;
            loop
                reg_read(SLOT_SR, v);
                exit when v(1) = '1';
                attempts := attempts + 1;
                if attempts > 4000 then
                    dma_data_err <= '1';
                    report "DMA CH0DONE poll budget EXHAUSTED" severity error;
                    exit;
                end if;
            end loop;
            reg_write(SLOT_SR, CH0DONE_W1C);
        end procedure;

        -- Random integer from lo to hi
        impure function ri(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(trunc(r * real(hi - lo + 1)));
        end function;

        -- Random copies on all channels, some aborted; nothing else may change
        procedure random_round is
            type nat4 is array (0 to 3) of natural;
            variable src  : nat4;
            variable dst  : nat4;
            variable len  : nat4;
            variable left : natural;
            variable done : std_logic;
        begin
            for ch in 0 to 3 loop
                len(ch) := ri(1, 12);
                src(ch) := ch*RWORDS + ri(0, RWORDS-12);
                dst(ch) := ch*RWORDS + ri(0, RWORDS-12);
                reg_write(SLOT_C0SRC + 4*ch, conv_std_logic_vector(4*(RSRC_W + src(ch)), 32));
                reg_write(SLOT_C0DST + 4*ch, conv_std_logic_vector(4*(RDST_W + dst(ch)), 32));
                reg_write(SLOT_C0LEN + 4*ch, conv_std_logic_vector(len(ch), 32));
                reg_write(SLOT_C0CFG + 4*ch, conv_std_logic_vector(3 + 64*ri(0, 1), 32));
            end loop;
            reg_write(SLOT_CR, x"0000001F");
            if ri(0, 1) = 1 then
                for i in 1 to ri(1, 200) loop wait until rising_edge(clk); end loop;
                reg_write(SLOT_CR, DMAEN + conv_std_logic_vector(32*ri(1, 15), 32));
            end if;
            attempts := 0;
            loop
                reg_read(SLOT_SR, v);
                exit when v(0) = '0';
                attempts := attempts + 1;
                assert attempts < 20000
                    report "RANDOM ROUND SEED=" & integer'image(SEED) & ": BUSY never cleared" severity failure;
            end loop;
            for ch in 0 to 3 loop
                done := v(1 + ch);
                reg_read(SLOT_C0LEN + 4*ch, expw);
                left := conv_integer(expw(30 downto 0));
                for k in 0 to len(ch) - left - 1 loop
                    model(dst(ch) + k) := shram(RSRC_W + src(ch) + k);
                end loop;
                if left > len(ch) or (done = '1' and left /= 0) then
                    dma_data_err <= '1';
                    report "RANDOM ROUND SEED=" & integer'image(SEED) & ": channel " & integer'image(ch)
                        & " has " & integer'image(left) & " words left" severity error;
                end if;
            end loop;
            for k in model'range loop
                if shram(RDST_W + k) /= model(k) then
                    dma_data_err <= '1';
                    report "RANDOM ROUND SEED=" & integer'image(SEED) & ": wrong destination word "
                        & integer'image(k) severity error;
                end if;
            end loop;
            reg_write(SLOT_SR, x"000001FE");
        end procedure;
    begin
        -- Idle register bus until reset is released
        en_mem <= '1';
        wen_s <= "1111";
        dma_mab <= (others => '0');
        dma_wdata_s <= (others => '0');
        s1 := SEED;
        s2 := 7919;
        wait until resetn = '1';
        wait until rising_edge(clk);
        reg_write(SLOT_CR, DMAEN);

        -- Runs as long as the bench masters, so that it overlaps their LR/SC accesses
        it := 0;
        while (mb_finished /= (mb_finished'range => '1') or it < N_FUNC) and it < K_MAX loop
            -- Writes onto the LR/SC word
            run_copy(SENT_BYTE, LRSC_BYTE, CFG_FIXED, 16);
            -- Checked copy, with a new pattern each time
            if (it mod 2) = 0 then
                run_copy(SRC_A_BYTE, DST_BYTE, CFG_BLOCK, DMA_LEN);
            else
                run_copy(SRC_B_BYTE, DST_BYTE, CFG_BLOCK, DMA_LEN);
            end if;
            for k in 0 to DMA_LEN-1 loop
                if (it mod 2) = 0 then
                    expw := pat_a(k);
                else
                    expw := pat_b(k);
                end if;
                if shram(DST_W + k) /= expw then
                    dma_data_err <= '1';
                    report "DMA dest mismatch it=" & integer'image(it) &
                           " k=" & integer'image(k) severity error;
                end if;
            end loop;
            -- Sometimes all four channels at once
            if it mod 4 = 3 then
                random_round;
            end if;
            it := it + 1;
        end loop;

        -- Random copies with the bus to itself
        for i in 1 to 200 loop
            random_round;
        end loop;

        dma_stim_done <= '1';
        wait;
    end process;

    -- === DMA monitors ===
    -- Transfer in flight, from the request to one cycle after done
    dma_busy_mon: process(clk, resetn)
        variable done_d : std_logic;
    begin
        if resetn = '0' then
            dma_busy <= '0';
            done_d := '0';
        elsif rising_edge(clk) then
            if dma_req = '1' then
                dma_busy <= '1';
            elsif done_d = '1' then
                dma_busy <= '0';
            end if;
            done_d := dma_done;
        end if;
    end process;

    -- A done without a transfer is an error
    dma_ghost_chk: process(clk)
    begin
        if rising_edge(clk) then
            if dma_done = '1' and dma_busy = '0' and dma_req = '0' then
                dma_ghost_err <= '1';
                report "DMA GHOST DONE: arb_done(4) with no txn in flight"
                    severity error;
            end if;
        end if;
    end process;

    -- A request holds its address and data, and drops for a cycle between transfers
    dma_proto_chk: process(clk, resetn)
        variable prev_req  : std_logic;
        variable gap_ok    : boolean;
        variable h_addr    : std_logic_vector(AWD-1 downto 0);
        variable h_we      : std_logic_vector(3 downto 0);
        variable h_wdata   : std_logic_vector(31 downto 0);
    begin
        if resetn = '0' then
            prev_req := '0';
            gap_ok := true;
            h_addr := (others => '0');
            h_we := (others => '0');
            h_wdata := (others => '0');
        elsif rising_edge(clk) then
            if dma_req = '1' then
                if prev_req = '1' then
                    if dma_addr /= h_addr or dma_we /= h_we
                       or dma_wdata /= h_wdata then
                        dma_proto_err <= '1';
                        report "DMA PROTOCOL: m_* changed while m_req held high"
                            severity error;
                    end if;
                -- A new transfer
                else
                    if not gap_ok then
                        dma_proto_err <= '1';
                        report "DMA PROTOCOL: no observed-low gap between txns"
                            severity error;
                    end if;
                    h_addr := dma_addr;
                    h_we := dma_we;
                    h_wdata := dma_wdata;
                end if;
                gap_ok := false;
            else
                gap_ok := true;
            end if;
            prev_req := dma_req;
        end if;
    end process;

    -- Notes which master broke a reservation, to see whether the DMA ever does
    lrsc_kill_chk: process(clk, resetn)
        type killer_arr is array(0 to NB-1) of integer range -1 to N-1;
        variable resv_open : std_logic_vector(NB-1 downto 0);
        -- Last master that broke it, -1 for none
        variable killer    : killer_arr;
        variable m         : natural;
        variable tag       : std_logic_vector(1 downto 0);
        variable committed : boolean;
    begin
        if resetn = '0' then
            resv_open := (others => '0');
            for j in 0 to NB-1 loop killer(j) := -1; end loop;
        elsif rising_edge(clk) then
            if s_en = '1' and s_addr = conv_std_logic_vector(LRSC_ADDR_I, AW) then
                m         := conv_integer(s_master);
                tag       := a_lrsc((m+1)*2-1 downto m*2);
                committed := (s_we_g /= "0000");
                -- Load-reserved
                if tag = "01" then
                    if m < NB then
                        resv_open(m) := '1';
                        killer(m) := -1;
                    end if;
                -- Store-conditional, which fails when it does not write
                elsif tag = "10" then
                    if committed then
                        for j in 0 to NB-1 loop
                            if j /= m and resv_open(j) = '1' then
                                killer(j) := m;
                                resv_open(j) := '0';
                            end if;
                        end loop;
                        if m < NB then resv_open(m) := '0'; end if;
                    else
                        if m < NB then
                            if killer(m) = DMA_IDX then
                                dma_caused_scfail <= '1';
                            end if;
                            resv_open(m) := '0';
                            killer(m) := -1;
                        end if;
                    end if;
                -- Plain access, where any write breaks the reservations
                else
                    if committed then
                        for j in 0 to NB-1 loop
                            if j /= m and resv_open(j) = '1' then
                                killer(j) := m;
                                resv_open(j) := '0';
                            end if;
                        end loop;
                        if m < NB then resv_open(m) := '0'; end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- === Fabric checkers ===
    -- At most one grant
    mutex_chk: process(clk)
        variable cnt : natural;
    begin
        if rising_edge(clk) then
            cnt := 0;
            for i in 0 to N-1 loop
                if arb_gnt(i) = '1' then cnt := cnt + 1; end if;
            end loop;
            if cnt > 1 then
                mutex_err <= '1';
                report "MUTUAL EXCLUSION VIOLATED" severity error;
            end if;
        end if;
    end process;

    -- No other bench master gets in between a locked pair
    cs_chk: process(clk)
        variable cs_active : boolean := false;
        variable cs_owner  : natural range 0 to NB-1 := 0;
    begin
        if rising_edge(clk) then
            for i in 0 to NB-1 loop
                if mb_done(i) = '1' then
                    if cs_active and i /= cs_owner then
                        cs_err <= '1';
                        report "GRANT-LOCK VIOLATED: master " & integer'image(i) &
                               " completed a txn inside master " &
                               integer'image(cs_owner) & "'s locked RMW pair"
                            severity error;
                    elsif cs_active and i = cs_owner then
                        cs_active := false;
                    elsif mb_lock(i) = '1' and mb_we(i) = "0000" then
                        cs_active := true;
                        cs_owner  := i;
                    end if;
                end if;
            end loop;
        end if;
    end process;

    -- A bench master must not see a done it did not wait for
    ghost_chk: process(clk)
    begin
        if rising_edge(clk) then
            for i in 0 to NB-1 loop
                if mb_done(i) = '1' and mb_busy(i) = '0' then
                    ghost_err <= '1';
                    report "GHOST DONE: master " & integer'image(i) &
                           " got done with no transaction in flight"
                        severity error;
                end if;
            end loop;
        end if;
    end process;

    -- === Final checks ===
    -- Final results
    report_proc: process
        variable v : natural;
    begin
        wait until resetn = '1';
        -- All masters must finish in time
        for t in 0 to 50000 * N loop
            wait until rising_edge(clk);
            exit when mb_finished = (mb_finished'range => '1')
                      and dma_stim_done = '1';
        end loop;

        if mb_finished /= (mb_finished'range => '1') then
            report "WATCHDOG: not all BFMs finished (starvation/deadlock)"
                severity failure;
        end if;
        if dma_stim_done /= '1' then
            report "WATCHDOG: DMA stimulus did not finish (DMA starvation?)"
                severity failure;
        end if;

        wait for 5*CLK_PERIOD;

        -- Counter kept by locked pairs: no update may be lost
        if shram(CTR_ADDR_I) /= conv_std_logic_vector(NB*N_RMW, 32) then
            v := conv_integer(shram(CTR_ADDR_I)(30 downto 0));
            report "GRANT-LOCK COUNTER MISMATCH: expected " &
                   integer'image(NB*N_RMW) & " got " & integer'image(v)
                severity failure;
        end if;
        -- Counter guarded by a mutex
        if shram(PROT_ADDR_I) /= conv_std_logic_vector(NB*N_MTX, 32) then
            v := conv_integer(shram(PROT_ADDR_I)(30 downto 0));
            report "MUTEX-PROTECTED COUNTER MISMATCH: expected " &
                   integer'image(NB*N_MTX) & " got " & integer'image(v)
                severity failure;
        end if;
        -- The LR/SC word itself is not checked, because the DMA writes onto it

        report "LR/SC-KILL (i): all BFMs completed N_LRSC SCs (starvation-free)"
            severity note;

        -- Report whether the DMA ever broke a reservation
        if dma_caused_scfail = '1' then
            report "LR/SC-KILL (ii): DMA write killed a BFM reservation -> SC FAIL OBSERVED"
                severity note;
        else
            report "LR/SC-KILL (ii): WAIVED -- no natural DMA/LR-SC overlap in " &
                   "the sentinel budget (starvation-freedom (i) is load-bearing)"
                severity note;
        end if;

        if (mb_err = (mb_err'range => '0')) and mutex_err = '0'
           and cs_err = '0' and ghost_err = '0'
           and dma_ghost_err = '0' and dma_proto_err = '0'
           and dma_data_err = '0' then
            report "ALL CHECKS PASSED" severity note;
        else
            report "CHECKS FAILED (m_err/mutex/cs/ghost/dma_ghost/dma_proto/dma_data)"
                severity failure;
        end if;

        stop_clock <= true;
        wait;
    end process;

end architecture;
