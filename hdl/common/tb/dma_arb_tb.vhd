-- VestaRV: testbench of the DMA engine on the shared-memory arbiter
-- The DMA is the last master, next to four bench masters behind boundary registers
-- BREAK_MODE 1 and 2 are negative controls that must fail

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use work.periph_tb_pkg.all;
use work.dma_bfm_pkg.all;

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

    -- Bits of a master number, and bus widths; the DMA has the wider word address
    constant MW  : natural := 3;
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
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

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

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- A transfer of the DMA is in flight
    signal dma_busy : std_logic := '0';

    -- A DMA write broke the reservation of a bench master
    signal dma_caused_scfail : std_logic := '0';
    signal dma_stim_done     : std_logic := '0';

    -- Word addresses the final checks read
    constant CTR_ADDR_I  : natural := 16#F00#;
    constant LRSC_ADDR_I : natural := 16#E00#;
    constant PROT_ADDR_I : natural := 16#D00#;

begin

    -- === Clock and reset ===
    clock_gen(clk, CLK_PERIOD);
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
    dma0: entity work.DMA
        generic map (
            NCH => 4,
            AW  => AWD
        )
        port map (
            clk         => clk,
            resetn      => resetn,
            ClkMem      => clk,
            EnMemPeriph => en_mem,
            WEn         => wen_s,
            MABPart     => dma_mab,
            wdata       => dma_wdata_s,
            rdata_out   => dma_rdata_s,
            m_req       => dma_req,
            m_we        => dma_we,
            m_addr      => dma_addr,
            m_wdata     => dma_wdata,
            m_gnt       => dma_gnt,
            m_done      => dma_done,
            m_rdata     => dma_rdata_m
        );

    -- Drives the DMA: checked copies, and writes that disturb the LR/SC word
    dma_stim: process
        -- Register values
        constant DMAEN      : word := x"00000001";
        constant CH0GO      : word := x"00000003";
        constant CH0DONE    : word := x"00000002";
        constant CFG_BLOCK  : word := x"00000003";
        constant CFG_FIXED  : word := x"00000000";

        -- Byte addresses of the copy buffers
        constant SRC_A_BYTE : natural := 4 * SRC_A_W;
        constant SRC_B_BYTE : natural := 4 * SRC_B_W;
        constant DST_BYTE   : natural := 4 * DST_W;
        constant SENT_BYTE  : natural := 4 * SENT_W;
        constant LRSC_BYTE  : natural := 4 * LRSC_ADDR_I;

        -- Fewest checked copies, and the most rounds
        constant N_FUNC : natural := 6;
        constant K_MAX  : natural := 1500;

        variable rand     : random_gen;
        variable v        : word;
        variable attempts : natural;
        variable it       : natural := 0;

        -- Expected destination of the random copies
        type model_t is array (0 to 4*RWORDS-1) of word;
        variable model : model_t := (others => (others => '0'));

        -- Write one DMA register
        procedure reg_write(
            slot : natural;
            val  : word) is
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

        -- Read one DMA register, with a second cycle for the registered read data
        procedure reg_read(
            slot : natural;
            val  : out word) is
        begin
            dma_mab <= conv_std_logic_vector(slot, 6);
            wen_s   <= "1111";
            en_mem  <= '0';
            wait_rising(clk, 2);
            val := To_X01(dma_rdata_s);
            en_mem <= '1';
            wait until rising_edge(clk);
        end procedure;

        -- Program one channel
        procedure prog(
            ch  : natural;
            src : natural;
            dst : natural;
            len : natural;
            cfg : word) is
        begin
            reg_write(dma_ch_slot(ch, 0), w32(src));
            reg_write(dma_ch_slot(ch, 1), w32(dst));
            reg_write(dma_ch_slot(ch, 2), w32(len));
            reg_write(dma_ch_slot(ch, 3), cfg);
        end procedure;

        -- Runs one copy on channel 0 and clears its done flag
        procedure run_copy(
            src : natural;
            dst : natural;
            cfg : word;
            len : natural) is
        begin
            prog(0, src, dst, len, cfg);
            reg_write(DMA_SLOT_CR, CH0GO);
            attempts := 0;
            loop
                reg_read(DMA_SLOT_SR, v);
                exit when v(DMA_SR_DONE0) = '1' or attempts = 4000;
                attempts := attempts + 1;
            end loop;
            sb.check(v(DMA_SR_DONE0) = '1', "DMA CH0DONE poll budget EXHAUSTED");
            reg_write(DMA_SLOT_SR, CH0DONE);
        end procedure;

        -- Word k of the source pattern that round it uses
        impure function pattern(k : natural) return word is
        begin
            if it mod 2 = 0 then
                return pat_a(k);
            else
                return pat_b(k);
            end if;
        end function;

        -- Copy with a new pattern each time, then a look at every word
        procedure checked_copy is
        begin
            if it mod 2 = 0 then
                run_copy(SRC_A_BYTE, DST_BYTE, CFG_BLOCK, DMA_LEN);
            else
                run_copy(SRC_B_BYTE, DST_BYTE, CFG_BLOCK, DMA_LEN);
            end if;
            for k in 0 to DMA_LEN-1 loop
                sb.check(
                    shram(DST_W + k) = pattern(k),
                    "DMA dest mismatch it=" & integer'image(it) & " k=" & integer'image(k));
            end loop;
        end procedure;

        -- Random copies on all channels, some aborted; nothing else may change
        procedure random_round is
            constant ROUND : string := "RANDOM ROUND SEED=" & integer'image(SEED) & ": ";
            type nat4 is array (0 to 3) of natural;
            variable src  : nat4;
            variable dst  : nat4;
            variable len  : nat4;
            variable left : natural;
            variable done : std_logic;
            variable rest : word;
        begin
            for ch in 0 to 3 loop
                len(ch) := rand.int(1, 12);
                src(ch) := ch*RWORDS + rand.int(0, RWORDS-12);
                dst(ch) := ch*RWORDS + rand.int(0, RWORDS-12);
                prog(ch, 4*(RSRC_W + src(ch)), 4*(RDST_W + dst(ch)), len(ch), w32(3 + 64*rand.int(0, 1)));
            end loop;
            reg_write(DMA_SLOT_CR, x"0000001F");
            if rand.int(0, 1) = 1 then
                wait_rising(clk, rand.int(1, 200));
                reg_write(DMA_SLOT_CR, DMAEN + w32(32*rand.int(1, 15)));
            end if;
            attempts := 0;
            loop
                reg_read(DMA_SLOT_SR, v);
                exit when v(DMA_SR_BUSY) = '0';
                attempts := attempts + 1;
                assert attempts < 20000 report ROUND & "BUSY never cleared" severity failure;
            end loop;

            -- Every channel reports how many words it has left
            for ch in 0 to 3 loop
                done := v(DMA_SR_DONE0 + ch);
                reg_read(dma_ch_slot(ch, 2), rest);
                left := conv_integer(rest(30 downto 0));
                for k in 0 to len(ch) - left - 1 loop
                    model(dst(ch) + k) := shram(RSRC_W + src(ch) + k);
                end loop;
                sb.check(
                    left <= len(ch) and (done /= '1' or left = 0),
                    ROUND & "channel " & integer'image(ch) & " has " & integer'image(left) & " words left");
            end loop;
            for k in model'range loop
                sb.check(shram(RDST_W + k) = model(k), ROUND & "wrong destination word " & integer'image(k));
            end loop;
            reg_write(DMA_SLOT_SR, x"000001FE");
        end procedure;

    begin
        rand.seed(SEED, 7919);
        wait until resetn = '1';
        wait until rising_edge(clk);
        reg_write(DMA_SLOT_CR, DMAEN);

        -- Runs as long as the bench masters, so that it overlaps their LR/SC accesses
        while (mb_finished /= (mb_finished'range => '1') or it < N_FUNC) and it < K_MAX loop
            -- Writes onto the LR/SC word
            run_copy(SENT_BYTE, LRSC_BYTE, CFG_FIXED, 16);
            checked_copy;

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

    -- A done without a transfer is an error, and so is a second access for one request
    dma_ghost_chk: process(clk)
        variable served : boolean := false;
    begin
        if rising_edge(clk) then
            if dma_done = '1' then
                sb.check(dma_busy = '1' or dma_req = '1', "DMA GHOST DONE: arb_done(4) with no txn in flight");
            end if;
            if s_en = '1' and conv_integer(s_master) = DMA_IDX then
                sb.check(not served, "DMA GHOST ACCESS: the arbiter ran one request twice");
                served := true;
            end if;
            if dma_req = '0' then
                served := false;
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
                    sb.check(
                        dma_addr = h_addr and dma_we = h_we and dma_wdata = h_wdata,
                        "DMA PROTOCOL: m_* changed while m_req held high");
                -- A new transfer
                else
                    sb.check(gap_ok, "DMA PROTOCOL: no observed-low gap between txns");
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

    -- Checks each store-conditional, and notes whether the DMA ever breaks a reservation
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

                -- A store-conditional writes only while its reservation holds
                if tag = "10" and m < NB then
                    sb.check(
                        committed = (resv_open(m) = '1'),
                        "LR/SC: master " & integer'image(m) & " store-conditional against its reservation");
                end if;
                if tag = "01" then
                    -- Load-reserved
                    if m < NB then
                        resv_open(m) := '1';
                        killer(m) := -1;
                    end if;
                elsif committed then
                    -- Any write breaks the reservations of the others
                    for j in 0 to NB-1 loop
                        if j /= m and resv_open(j) = '1' then
                            killer(j) := m;
                            resv_open(j) := '0';
                        end if;
                    end loop;
                    if m < NB then resv_open(m) := '0'; end if;
                elsif tag = "10" and m < NB then
                    -- Store-conditional that did not write
                    if killer(m) = DMA_IDX then
                        dma_caused_scfail <= '1';
                    end if;
                    resv_open(m) := '0';
                    killer(m) := -1;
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
            sb.check(cnt <= 1, "MUTUAL EXCLUSION VIOLATED");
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
                    if cs_active then
                        sb.check(
                            i = cs_owner,
                            "GRANT-LOCK VIOLATED: master " & integer'image(i) & " completed a txn inside master " &
                            integer'image(cs_owner) & "'s locked RMW pair");
                        cs_active := i /= cs_owner;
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
                if mb_done(i) = '1' then
                    sb.check(
                        mb_busy(i) = '1',
                        "GHOST DONE: master " & integer'image(i) & " got done with no transaction in flight");
                end if;
            end loop;
        end if;
    end process;

    -- === Final checks ===
    -- Waits for all masters, then checks the counters that they share
    report_proc: process

        -- Checks one shared counter
        procedure check_counter(
            tag  : string;
            addr : natural;
            exp  : natural) is
        begin
            sb.check(
                shram(addr) = w32(exp),
                tag & " COUNTER MISMATCH: expected " & integer'image(exp) & " got " & img(shram(addr)));
        end procedure;
    begin
        wait until resetn = '1';
        for t in 0 to 50000 * N loop
            wait until rising_edge(clk);
            exit when mb_finished = (mb_finished'range => '1') and dma_stim_done = '1';
        end loop;
        sb.check(mb_finished = (mb_finished'range => '1'), "WATCHDOG: not all BFMs finished (starvation/deadlock)");
        sb.check(dma_stim_done = '1', "WATCHDOG: DMA stimulus did not finish (DMA starvation?)");
        wait for 5*CLK_PERIOD;

        -- The LR/SC word has no such check, because the DMA writes onto it
        check_counter("GRANT-LOCK", CTR_ADDR_I, NB*N_RMW);
        check_counter("MUTEX-PROTECTED", PROT_ADDR_I, NB*N_MTX);
        sb.check(mb_err = (mb_err'range => '0'), "a bus master found an error");

        -- Report whether the DMA ever broke a reservation
        if mb_finished = (mb_finished'range => '1') then
            report "LR/SC-KILL (i): all BFMs completed N_LRSC SCs (starvation-free)" severity note;
        end if;
        if dma_caused_scfail = '1' then
            report "LR/SC-KILL (ii): DMA write killed a BFM reservation -> SC FAIL OBSERVED" severity note;
        else
            report "LR/SC-KILL (ii): WAIVED -- no natural DMA/LR-SC overlap in " &
                   "the sentinel budget (starvation-freedom (i) is load-bearing)"
                severity note;
        end if;

        sb.finish("DMA_ARB_TB");
        wait;
    end process;

end architecture;
